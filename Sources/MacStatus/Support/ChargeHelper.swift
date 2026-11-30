import ChargeLimitKit
import Foundation

/// The app's side of the charge limit: talks to `MacStatusChargeHelper` over its socket, and installs or removes it
/// with an administrator password prompt (the helper needs root to write the SMC).
enum ChargeHelper {
    static var isInstalled: Bool { FileManager.default.fileExists(atPath: ChargeLimit.launchDaemonPath) }

    static func state() -> ChargeLimitState {
        guard let status = ChargeLimitSocket.request("get") else {
            return isInstalled ? .notResponding : .notInstalled
        }
        guard status.version == ChargeLimit.protocolVersion else { return .needsUpdate }
        if let error = status.error { return .failed(error) }
        return .active(status)
    }

    /// nil on success, otherwise what went wrong.
    static func setLimit(_ percent: Int) -> String? {
        guard let status = ChargeLimitSocket.request("set \(percent)") else { return "The charge helper isn't running" }
        return status.error
    }

    /// nil on success, otherwise what went wrong. `ChargeLimit.heatOff` turns the heat limit off.
    static func setHeatLimit(_ celsius: Int) -> String? {
        guard let status = ChargeLimitSocket.request("heat \(celsius)") else { return "The charge helper isn't running" }
        return status.error
    }

    /// Runs the bundled helper as root via an administrator prompt. Blocks until the prompt is answered.
    @discardableResult
    static func install() -> Bool { runAsAdministrator("--install") }

    @discardableResult
    static func uninstall() -> Bool { runAsAdministrator("--uninstall") }

    /// The helper ships next to the app's executable (Contents/MacOS in the bundle, or the SwiftPM build folder).
    private static var bundledHelperPath: String? {
        guard let executable = Bundle.main.executableURL else { return nil }
        let path = executable.deletingLastPathComponent().appendingPathComponent("MacStatusChargeHelper").path
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    private static func runAsAdministrator(_ argument: String) -> Bool {
        let helper = argument == "--uninstall" && bundledHelperPath == nil ? ChargeLimit.installedHelperPath : bundledHelperPath
        guard let helper else { return false }
        let literal = helper.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let prompt = argument == "--install"
            ? "MacStatus needs to install a helper that can pause battery charging."
            : "MacStatus needs to remove its battery charging helper."
        let script = "do shell script (quoted form of \"\(literal)\") & \" \(argument)\" with prompt \"\(prompt)\" with administrator privileges"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
