import Foundation
import IOKit

/// Reads and writes the SMC's charging-inhibit key. Writing needs root.
///
/// Apple Silicon firmware from macOS 15 on uses `CHTE` (ui32): 0 = charge normally, 1 = don't charge.
/// The older `CH0B`/`CH0C` pair is gone on that firmware (checked on an M4, macOS 26). Inhibiting charging
/// leaves the adapter powering the Mac, so the battery level just holds.
final class ChargeSMC {
    private static let structSize = 80
    private static let inhibitKey = fourCC("CHTE")

    private var connection: io_connect_t = 0

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    /// False on firmware without `CHTE`.
    var supportsChargeControl: Bool { keySize(Self.inhibitKey) == 4 }

    /// nil when the key can't be read.
    func isChargingPaused() -> Bool? {
        guard let bytes = read(Self.inhibitKey, size: 4) else { return nil }
        return bytes.contains { $0 != 0 }
    }

    @discardableResult
    func setChargingPaused(_ paused: Bool) -> Bool {
        write(Self.inhibitKey, bytes: paused ? [1, 0, 0, 0] : [0, 0, 0, 0])
    }

    // MARK: Raw access (same struct layout as the app's read-only SMC client)

    private enum Command: UInt8 { case read = 5, write = 6, keyInfo = 9 }

    private func keySize(_ key: UInt32) -> UInt32? {
        var input = [UInt8](repeating: 0, count: Self.structSize)
        input.withUnsafeMutableBytes { $0.storeBytes(of: key, toByteOffset: 0, as: UInt32.self) }
        input[42] = Command.keyInfo.rawValue
        return call(input)?.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 28, as: UInt32.self) }
    }

    private func read(_ key: UInt32, size: UInt32) -> [UInt8]? {
        var input = [UInt8](repeating: 0, count: Self.structSize)
        input.withUnsafeMutableBytes {
            $0.storeBytes(of: key, toByteOffset: 0, as: UInt32.self)
            $0.storeBytes(of: size, toByteOffset: 28, as: UInt32.self)
        }
        input[42] = Command.read.rawValue
        return call(input).map { Array($0[48..<(48 + Int(size))]) }
    }

    private func write(_ key: UInt32, bytes: [UInt8]) -> Bool {
        var input = [UInt8](repeating: 0, count: Self.structSize)
        input.withUnsafeMutableBytes {
            $0.storeBytes(of: key, toByteOffset: 0, as: UInt32.self)
            $0.storeBytes(of: UInt32(bytes.count), toByteOffset: 28, as: UInt32.self)
        }
        input[42] = Command.write.rawValue
        input.replaceSubrange(48..<(48 + bytes.count), with: bytes)
        return call(input) != nil
    }

    private func call(_ input: [UInt8]) -> [UInt8]? {
        var output = [UInt8](repeating: 0, count: Self.structSize)
        var outputSize = Self.structSize
        let status = input.withUnsafeBytes { inBuf in
            output.withUnsafeMutableBytes { outBuf in
                IOConnectCallStructMethod(connection, 2, inBuf.baseAddress, Self.structSize, outBuf.baseAddress, &outputSize)
            }
        }
        guard status == KERN_SUCCESS, output[40] == 0 else { return nil }
        return output
    }

    private static func fourCC(_ string: String) -> UInt32 {
        string.utf8.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }
}
