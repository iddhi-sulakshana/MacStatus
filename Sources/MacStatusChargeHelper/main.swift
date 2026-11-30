import ChargeLimitKit
import Darwin
import Foundation
import IOKit
import IOKit.ps
import SystemConfiguration

// MacStatusChargeHelper: a root LaunchDaemon that stops charging once the battery reaches the user's limit.
//
//   MacStatusChargeHelper --install     as root: copy itself to /Library/PrivilegedHelperTools, add the LaunchDaemon, start it
//   MacStatusChargeHelper --uninstall   as root: stop it (charging is turned back on) and remove its files
//   MacStatusChargeHelper               run as the daemon (launchd does this)
//
// Two reasons pause charging, and either one is enough: the battery level reached the limit, or the battery
// temperature reached the heat limit (charging resumes once it has cooled `ChargeLimit.heatHysteresis` degrees).
//
// It can't act while the Mac sleeps: if charging is running when the Mac goes to sleep it keeps running,
// and the limit is applied again on wake. If charging was already paused, the SMC keeps it paused.

let arguments = CommandLine.arguments
if arguments.contains("--install") { exit(Installer.install()) }
if arguments.contains("--uninstall") { exit(Installer.uninstall()) }

let daemon = Daemon()
daemon.start()
CFRunLoopRun()

// MARK: - Daemon

final class Daemon {
    /// Charging resumes once the battery drops this far below the limit, so it doesn't flip on and off at the edge.
    private static let hysteresis = 2
    private static let configDirectory = "/Library/Application Support/MacStatus"
    private static let configPath = configDirectory + "/charge-limit"
    private static let heatConfigPath = configDirectory + "/heat-limit"

    private let smc = ChargeSMC()
    private var limit = Daemon.loadSetting(configPath, range: ChargeLimit.range, default: 80)
    private var heatLimit = Daemon.loadSetting(heatConfigPath, range: ChargeLimit.heatRange, default: ChargeLimit.heatOff)
    /// Each rule's own decision; the SMC key is the OR of the two. Kept apart so that, say, a heat pause ending
    /// inside the level rule's hysteresis band doesn't read as a level pause.
    private var pausedForLevel = false
    private var pausedForHeat = false
    private var lastTemperature: Double?
    private var listener: Int32 = -1
    private var sources: [DispatchSourceProtocol] = []

    private var unsupportedReason: String? {
        guard let smc else { return "Can't open the SMC" }
        return smc.supportsChargeControl ? nil : "This Mac's firmware has no charging control key (CHTE)"
    }

    func start() {
        // A paused SMC key at start means the previous run was holding at the limit.
        pausedForLevel = smc?.isChargingPaused() ?? false
        log("starting, limit \(limit)%, heat limit \(heatLimit >= ChargeLimit.heatOff ? "off" : "\(heatLimit) °C")")
        for signalNumber in [SIGTERM, SIGINT, SIGHUP] {
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .main)
            source.setEventHandler { [weak self] in self?.shutDown() }
            source.resume()
            sources.append(source)
        }

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now(), repeating: 10, leeway: .seconds(1))
        timer.setEventHandler { [weak self] in self?.evaluate() }
        timer.resume()
        sources.append(timer)

        // Plugging in or unplugging reacts right away instead of on the next timer tick.
        if let source = IOPSNotificationCreateRunLoopSource({ _ in daemon.evaluate() }, nil)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }

        listen()
    }

    /// Level rule: pause at or above the limit, resume `hysteresis` points below, keep the previous decision in between.
    /// Heat rule: pause at or above the heat limit, resume `heatHysteresis` degrees below.
    func evaluate() {
        guard let smc, smc.supportsChargeControl else { return }
        let battery = Self.battery()
        lastTemperature = battery.temperature

        if limit >= ChargeLimit.off {
            pausedForLevel = false
        } else if let percent = battery.percent {
            if percent >= limit { pausedForLevel = true } else if percent <= limit - Self.hysteresis { pausedForLevel = false }
        }

        if heatLimit >= ChargeLimit.heatOff {
            pausedForHeat = false
        } else if let temperature = battery.temperature {
            if temperature >= Double(heatLimit) {
                pausedForHeat = true
            } else if temperature <= Double(heatLimit) - ChargeLimit.heatHysteresis {
                pausedForHeat = false
            }
        }

        let shouldPause = pausedForLevel || pausedForHeat
        let paused = smc.isChargingPaused()
        guard paused != shouldPause else { return }
        let reason = [pausedForLevel ? "level" : nil, pausedForHeat ? "heat" : nil].compactMap { $0 }.joined(separator: "+")
        let reading = "\(battery.percent.map { "\($0)%" } ?? "?"), \(battery.temperature.map { String(format: "%.1f °C", $0) } ?? "?")"
        if smc.setChargingPaused(shouldPause) {
            log(shouldPause ? "paused charging (\(reason)) at \(reading)" : "resumed charging at \(reading)")
        } else {
            log("failed to \(shouldPause ? "pause" : "resume") charging")
        }
    }

    /// Never leave the Mac unable to charge once the helper is gone.
    private func shutDown() {
        smc?.setChargingPaused(false)
        unlink(ChargeLimit.socketPath)
        log("stopped, charging turned back on")
        exit(0)
    }

    // MARK: Socket

    private func listen() {
        unlink(ChargeLimit.socketPath)
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { return log("socket() failed: \(errno)") }
        let bound = ChargeLimitSocket.withAddress(ChargeLimit.socketPath) { bind(listener, $0, $1) }
        guard bound == 0 else { return log("bind() failed: \(errno)") }
        // Anyone may connect and read the status; `set` is checked against the console user below.
        chmod(ChargeLimit.socketPath, 0o666)
        guard Darwin.listen(listener, 8) == 0 else { return log("listen() failed: \(errno)") }

        let source = DispatchSource.makeReadSource(fileDescriptor: listener, queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            let client = accept(self.listener, nil, nil)
            if client >= 0 { self.handle(client) }
        }
        source.resume()
        sources.append(source)
    }

    private func handle(_ client: Int32) {
        defer { close(client) }
        ChargeLimitSocket.configure(client, timeout: 1)
        guard let line = ChargeLimitSocket.readLine(client, maxBytes: 128) else { return }

        var error = unsupportedReason
        let words = line.split(separator: " ")
        switch words.first {
        case "get":
            break
        case "set" where error == nil:
            var uid: uid_t = 0, gid: gid_t = 0
            if getpeereid(client, &uid, &gid) != 0 || !Self.mayChangeLimit(uid) {
                error = "Only the logged-in user can change the charge limit"
            } else if words.count == 2, let value = Int(words[1]), ChargeLimit.range.contains(value) {
                limit = value
                Self.saveSetting(value, to: Self.configPath)
                log("limit set to \(value)%")
                evaluate()
            } else {
                error = "The limit must be between \(ChargeLimit.range.lowerBound) and \(ChargeLimit.range.upperBound)"
            }
        case "heat" where error == nil:
            var uid: uid_t = 0, gid: gid_t = 0
            if getpeereid(client, &uid, &gid) != 0 || !Self.mayChangeLimit(uid) {
                error = "Only the logged-in user can change the heat limit"
            } else if words.count == 2, let value = Int(words[1]), ChargeLimit.heatRange.contains(value) {
                heatLimit = value
                Self.saveSetting(value, to: Self.heatConfigPath)
                log("heat limit set to \(value >= ChargeLimit.heatOff ? "off" : "\(value) °C")")
                evaluate()
            } else {
                error = "The heat limit must be between \(ChargeLimit.heatRange.lowerBound) and \(ChargeLimit.heatRange.upperBound) °C"
            }
        case "set", "heat":
            break
        default:
            error = "Unknown request"
        }

        let status = ChargeLimitStatus(limit: limit, chargingPaused: smc?.isChargingPaused() ?? false,
                                       heatLimit: heatLimit, pausedForHeat: pausedForHeat,
                                       batteryTemperature: lastTemperature ?? Self.battery().temperature, error: error)
        if let data = try? JSONEncoder().encode(status) {
            _ = ChargeLimitSocket.writeAll(client, String(decoding: data, as: UTF8.self) + "\n")
        }
    }

    /// Root, or whoever is logged in at the screen.
    private static func mayChangeLimit(_ uid: uid_t) -> Bool {
        if uid == 0 { return true }
        var consoleUID: uid_t = 0
        guard SCDynamicStoreCopyConsoleUser(nil, &consoleUID, nil) != nil else { return false }
        return uid == consoleUID
    }

    // MARK: State

    /// Percent, and temperature in °C: the same `AppleSmartBattery` values the app's energy card shows.
    private static func battery() -> (percent: Int?, temperature: Double?) {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return (nil, nil) }
        defer { IOObjectRelease(service) }
        func number(_ key: String) -> NSNumber? {
            IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber
        }
        var percent: Int?
        if let current = number("CurrentCapacity")?.intValue {
            // Apple Silicon reports percent directly; Intel reports mAh against MaxCapacity.
            let maximum = number("MaxCapacity")?.intValue ?? 100
            percent = maximum > 100 ? current * 100 / maximum : current
        }
        // Hundredths of a degree. Implausible readings are dropped rather than acted on.
        let temperature = number("Temperature").map { $0.doubleValue / 100 }.flatMap { (0...90).contains($0) ? $0 : nil }
        return (percent, temperature)
    }

    private static func loadSetting(_ path: String, range: ClosedRange<Int>, default fallback: Int) -> Int {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8),
              let value = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              range.contains(value) else { return fallback }
        return value
    }

    private static func saveSetting(_ value: Int, to path: String) {
        try? FileManager.default.createDirectory(atPath: configDirectory, withIntermediateDirectories: true)
        try? "\(value)\n".write(toFile: path, atomically: true, encoding: .utf8)
    }

    fileprivate static func removeConfig() {
        try? FileManager.default.removeItem(atPath: configPath)
        try? FileManager.default.removeItem(atPath: heatConfigPath)
        try? FileManager.default.removeItem(atPath: configDirectory) // only succeeds when empty
    }
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data("MacStatusChargeHelper: \(message)\n".utf8))
}

// MARK: - Install / uninstall

enum Installer {
    static func install() -> Int32 {
        guard getuid() == 0 else { log("--install must run as root"); return 1 }
        // Not Bundle.main: inside MacStatus.app that resolves to the app's own executable, not this helper.
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard proc_pidpath(getpid(), &buffer, UInt32(buffer.count)) > 0 else { return 1 }
        let source = String(cString: buffer)
        guard (source as NSString).lastPathComponent == "MacStatusChargeHelper" else {
            log("refusing to install \(source): not the helper binary")
            return 1
        }
        _ = launchctl(["bootout", "system/\(ChargeLimit.label)"]) // stops an older copy; that turns charging back on

        let files = FileManager.default
        do {
            try files.createDirectory(atPath: (ChargeLimit.installedHelperPath as NSString).deletingLastPathComponent,
                                      withIntermediateDirectories: true)
            if files.fileExists(atPath: ChargeLimit.installedHelperPath) {
                try files.removeItem(atPath: ChargeLimit.installedHelperPath)
            }
            try files.copyItem(atPath: source, toPath: ChargeLimit.installedHelperPath)
            chown(ChargeLimit.installedHelperPath, 0, 0)
            chmod(ChargeLimit.installedHelperPath, 0o755)

            let plist: [String: Any] = [
                "Label": ChargeLimit.label,
                "ProgramArguments": [ChargeLimit.installedHelperPath],
                "RunAtLoad": true,
                "KeepAlive": true,
                "ProcessType": "Background",
                "StandardErrorPath": "/var/log/\(ChargeLimit.label).log",
            ]
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: URL(fileURLWithPath: ChargeLimit.launchDaemonPath))
            chown(ChargeLimit.launchDaemonPath, 0, 0)
            chmod(ChargeLimit.launchDaemonPath, 0o644)
        } catch {
            log("install failed: \(error)")
            return 1
        }
        return launchctl(["bootstrap", "system", ChargeLimit.launchDaemonPath])
    }

    static func uninstall() -> Int32 {
        guard getuid() == 0 else { log("--uninstall must run as root"); return 1 }
        _ = launchctl(["bootout", "system/\(ChargeLimit.label)"])
        ChargeSMC()?.setChargingPaused(false) // in case the daemon wasn't running to do it
        for path in [ChargeLimit.launchDaemonPath, ChargeLimit.installedHelperPath, ChargeLimit.socketPath] {
            try? FileManager.default.removeItem(atPath: path)
        }
        Daemon.removeConfig()
        return 0
    }

    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return 1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
