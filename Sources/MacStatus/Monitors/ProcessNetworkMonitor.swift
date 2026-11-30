import Darwin
import Foundation

/// Per-app network throughput, grouped by app the same way as the CPU and memory lists.
///
/// macOS has no unprivileged API for per-process traffic, but `/usr/bin/nettop` can read the NetworkStatistics
/// counters of every process (system daemons included) without root. Each sample runs it once (`-L 1`, about 10 ms
/// of CPU) and diffs the per-process byte counters against the previous run. Streaming mode (`-d -s 1`) would also
/// catch connections that open and close between samples, but it keeps a core and a half busy, so it isn't used.
final class ProcessNetworkMonitor {
    struct Result {
        var download: [NetworkProcessUsage] = []
        var upload: [NetworkProcessUsage] = []
    }

    private struct Counters { var name: String; var received: UInt64; var sent: UInt64 }

    private var previous: [pid_t: Counters] = [:]
    private var previousTime: UInt64 = 0

    /// `resolveName` maps a pid to its app name (nil when libproc can't read it); `nettop` truncates names to 15 characters.
    func sample(limit: Int = 5, resolveName: (pid_t) -> String?) -> Result {
        guard let current = Self.readCounters() else { return Result() }
        let now = monotonicNanos()
        let elapsed = previousTime == 0 ? 0 : Double(now &- previousTime) / 1_000_000_000
        // A baseline older than a few seconds (the popup was closed in between) would average traffic over minutes.
        let hasBaseline = elapsed > 0 && elapsed < 5
        defer { previous = current; previousTime = now }
        guard hasBaseline else { return Result() }

        var downloadByName: [String: Double] = [:]
        var uploadByName: [String: Double] = [:]
        for (pid, counters) in current {
            var received = counters.received, sent = counters.sent
            if let old = previous[pid], old.name == counters.name {
                // Counters only cover the process's open connections, so they drop when one closes.
                received = counters.received >= old.received ? counters.received - old.received : 0
                sent = counters.sent >= old.sent ? counters.sent - old.sent : 0
            }
            // A pid missing from the last run had no connections then, so all of its bytes are new.
            guard received > 0 || sent > 0 else { continue }
            let name = resolveName(pid) ?? counters.name
            downloadByName[name, default: 0] += Double(received) / elapsed
            uploadByName[name, default: 0] += Double(sent) / elapsed
        }

        func top(_ values: [String: Double]) -> [NetworkProcessUsage] {
            values.filter { $0.value >= 1 }
                .sorted { $0.value > $1.value }
                .prefix(limit)
                .map { NetworkProcessUsage(name: $0.key, download: downloadByName[$0.key] ?? 0, upload: uploadByName[$0.key] ?? 0) }
        }
        return Result(download: top(downloadByName), upload: top(uploadByName))
    }

    // MARK: nettop

    /// One `nettop` snapshot: cumulative bytes per pid over the process's current connections.
    /// `-t external` leaves out loopback, matching the Network card, which only counts physical interfaces.
    private static func readCounters() -> [pid_t: Counters]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        process.arguments = ["-P", "-L", "1", "-x", "-t", "external", "-J", "bytes_in,bytes_out"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        // nettop exits by itself after one sample; the watchdog only guards against it hanging.
        let watchdog = DispatchWorkItem { [weak process] in if process?.isRunning == true { process?.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        guard process.terminationStatus == 0, let output = String(data: data, encoding: .utf8) else { return nil }
        return parse(output)
    }

    /// Lines look like `Brave Browser H.1492,3396731,93378,`. The name can contain dots and commas,
    /// so fields are taken from the end and the pid from after the last dot.
    private static func parse(_ output: String) -> [pid_t: Counters] {
        var result: [pid_t: Counters] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            var fields = line.split(separator: ",", omittingEmptySubsequences: false)
            if fields.last?.isEmpty == true { fields.removeLast() }
            guard fields.count >= 3,
                  let sent = UInt64(fields[fields.count - 1]),
                  let received = UInt64(fields[fields.count - 2]) else { continue }
            let label = fields[..<(fields.count - 2)].joined(separator: ",")
            guard let dot = label.lastIndex(of: "."), let pid = pid_t(label[label.index(after: dot)...]), pid > 0 else { continue }
            var name = String(label[..<dot])
            if name.hasPrefix("com.apple.") { name.removeFirst("com.apple.".count) }
            result[pid] = Counters(name: name.isEmpty ? "pid \(pid)" : name, received: received, sent: sent)
        }
        return result
    }
}
