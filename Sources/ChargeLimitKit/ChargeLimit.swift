import Darwin
import Foundation

/// Shared between the app and `MacStatusChargeHelper`, the root daemon that pauses charging at the limit.
public enum ChargeLimit {
    public static let label = "dev.iddhi.MacStatus.ChargeHelper"
    public static let socketPath = "/var/run/\(label).sock"
    public static let installedHelperPath = "/Library/PrivilegedHelperTools/\(label)"
    public static let launchDaemonPath = "/Library/LaunchDaemons/\(label).plist"

    /// Bumped whenever the helper changes, so the app can offer to update an older installed copy.
    public static let protocolVersion = 2

    /// 100 means no limit.
    public static let range = 20...100
    public static let off = 100
    public static let step = 5

    /// Battery temperature (°C, as `AppleSmartBattery` reports it) at which charging pauses. `heatOff` = no heat limit.
    public static let heatRange = 30...46
    public static let heatOff = 46
    /// Charging resumes once the battery has cooled this many degrees below the heat limit.
    public static let heatHysteresis = 3.0
}

/// The helper's answer to every request.
public struct ChargeLimitStatus: Codable, Equatable, Sendable {
    public var version: Int
    public var limit: Int
    /// True while the helper is holding charging off, for either reason.
    public var chargingPaused: Bool
    /// °C, `ChargeLimit.heatOff` = off. Optional so an older helper's answer still decodes (and shows as outdated).
    public var heatLimit: Int?
    /// True while charging is paused because the battery is too warm.
    public var pausedForHeat: Bool?
    /// The battery temperature the helper compared against, °C.
    public var batteryTemperature: Double?
    /// Set when the request failed, or when this Mac's SMC has no charging control.
    public var error: String?

    public init(version: Int = ChargeLimit.protocolVersion, limit: Int, chargingPaused: Bool,
                heatLimit: Int, pausedForHeat: Bool, batteryTemperature: Double?, error: String? = nil) {
        self.version = version
        self.limit = limit
        self.chargingPaused = chargingPaused
        self.heatLimit = heatLimit
        self.pausedForHeat = pausedForHeat
        self.batteryTemperature = batteryTemperature
        self.error = error
    }
}

/// One request per connection: the client writes a line (`get`, `set 80`, `heat 40`), the helper answers with one JSON line.
public enum ChargeLimitSocket {
    public static func request(_ line: String, timeout: TimeInterval = 2) -> ChargeLimitStatus? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        configure(fd, timeout: timeout)
        let connected = withAddress(ChargeLimit.socketPath) { connect(fd, $0, $1) }
        guard connected == 0, writeAll(fd, line + "\n"), let response = readLine(fd, maxBytes: 4096) else { return nil }
        return try? JSONDecoder().decode(ChargeLimitStatus.self, from: Data(response.utf8))
    }

    /// Read/write timeouts, and no SIGPIPE when the other side goes away.
    public static func configure(_ fd: Int32, timeout: TimeInterval) {
        var time = timeval(tv_sec: Int(timeout), tv_usec: Int32((timeout - floor(timeout)) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Reads up to the first newline (or EOF), at most `maxBytes`.
    public static func readLine(_ fd: Int32, maxBytes: Int) -> String? {
        var data = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 512)
        while data.count < maxBytes {
            let count = read(fd, &chunk, chunk.count)
            guard count > 0 else { break }
            data.append(contentsOf: chunk[..<count])
            if let newline = data.firstIndex(of: UInt8(ascii: "\n")) {
                data.removeSubrange(newline...)
                return String(decoding: data, as: UTF8.self)
            }
        }
        return data.isEmpty ? nil : String(decoding: data.prefix(maxBytes), as: UTF8.self)
    }

    public static func writeAll(_ fd: Int32, _ string: String) -> Bool {
        let bytes = Array(string.utf8)
        var offset = 0
        while offset < bytes.count {
            let written = bytes[offset...].withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
            guard written > 0 else { return false }
            offset += written
        }
        return true
    }
}
