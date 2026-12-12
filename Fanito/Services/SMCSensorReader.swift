import Foundation
import IOKit

nonisolated final class SMCSensorReader {
    private enum Command: UInt8 {
        case kernelIndex = 2
        case readBytes = 5
        case readKeyInfo = 9
    }

    struct KeyData {
        typealias Bytes = (
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
            UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
        )

        struct Version {
            var major: UInt8 = 0
            var minor: UInt8 = 0
            var build: UInt8 = 0
            var reserved: UInt8 = 0
            var release: UInt16 = 0
        }

        struct LimitData {
            var version: UInt16 = 0
            var length: UInt16 = 0
            var cpuLimit: UInt32 = 0
            var gpuLimit: UInt32 = 0
            var memoryLimit: UInt32 = 0
        }

        struct KeyInfo {
            var dataSize: IOByteCount32 = 0
            var dataType: UInt32 = 0
            var dataAttributes: UInt8 = 0
        }

        var key: UInt32 = 0
        var version = Version()
        var limitData = LimitData()
        var keyInfo = KeyInfo()
        var padding: UInt16 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: Bytes = (
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    private struct CachedKeyInfo {
        let dataSize: IOByteCount32
        let dataType: UInt32
    }

    private enum DataTypeCode {
        static let ui8: UInt32  = 0x7569_3820 // "ui8 "
        static let ui16: UInt32 = 0x7569_3136 // "ui16"
        static let ui32: UInt32 = 0x7569_3332 // "ui32"
        static let sp1e: UInt32 = 0x7370_3165 // "sp1e"
        static let sp3c: UInt32 = 0x7370_3363 // "sp3c"
        static let sp4b: UInt32 = 0x7370_3462 // "sp4b"
        static let sp5a: UInt32 = 0x7370_3561 // "sp5a"
        static let sp69: UInt32 = 0x7370_3639 // "sp69"
        static let sp78: UInt32 = 0x7370_3738 // "sp78"
        static let sp87: UInt32 = 0x7370_3837 // "sp87"
        static let sp96: UInt32 = 0x7370_3936 // "sp96"
        static let spa5: UInt32 = 0x7370_6135 // "spa5"
        static let spb4: UInt32 = 0x7370_6234 // "spb4"
        static let spf0: UInt32 = 0x7370_6630 // "spf0"
        static let fpe2: UInt32 = 0x6670_6532 // "fpe2"
        static let flt: UInt32  = 0x666c_7420 // "flt "
    }

    private static let smcKeyNotFoundResult: UInt8 = 0x84
    /// 核心风扇计数/转速键不永久记为不存在，避免睡眠唤醒瞬态误判
    private static let coreFanKeys: Set<UInt32> = {
        var keys: Set<UInt32> = [0x464e_756d] // "FNum"
        for i in 0..<8 {
            keys.insert(fanKeyCode(index: i, third: UInt8(ascii: "A"), fourth: UInt8(ascii: "c")))
        }
        return keys
    }()

    /// 故障测试使用独立的假连接，不能打开或关闭实际 SMC 端口。
    struct Probes {
        let uptime: () -> TimeInterval
        let open: () -> io_connect_t
        let close: (io_connect_t) -> Void
        let call: (io_connect_t, KeyData, inout KeyData) -> kern_return_t
    }

    private let probes: Probes?
    private var connection: io_connect_t = 0
    private var retryAfter: TimeInterval = 0
    /// 每个 SMC 键的 dataSize/dataType 是固件常量，缓存后省掉一半内核调用
    private var keyInfoCache: [UInt32: CachedKeyInfo] = [:]
    /// 固件明确返回 kSMCKeyNotFound (0x84) 的键在本机不存在，避免反复试探
    private var missingKeys: Set<UInt32> = []

    init(probes: Probes? = nil) {
        self.probes = probes
    }

    private var uptime: TimeInterval { probes?.uptime() ?? ProcessInfo.processInfo.systemUptime }

    private func openConnection() -> io_connect_t {
        if let probes { return probes.open() }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return 0 }
        defer { IOObjectRelease(service) }
        var port: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &port) == kIOReturnSuccess else { return 0 }
        return port
    }

    private func closeConnection() {
        guard connection != 0 else { return }
        if let probes { probes.close(connection) } else { IOServiceClose(connection) }
        connection = 0
    }

    deinit { closeConnection() }

    static func fourCharacterCode(_ string: String) -> UInt32? {
        let utf8 = string.utf8
        guard utf8.count == 4 else { return nil }
        var code: UInt32 = 0
        for byte in utf8 {
            code = (code << 8) | UInt32(byte)
        }
        return code
    }

    static func fanKeyCode(index: Int, third: UInt8, fourth: UInt8) -> UInt32 {
        (UInt32(UInt8(ascii: "F")) << 24)
            | (UInt32(UInt8(ascii: "0") + UInt8(index)) << 16)
            | (UInt32(third) << 8)
            | UInt32(fourth)
    }

    func value(for key: String) -> Double? {
        guard let keyCode = Self.fourCharacterCode(key) else { return nil }
        return value(forKeyCode: keyCode)
    }

    func value(forKeyCode keyCode: UInt32) -> Double? {
        guard !missingKeys.contains(keyCode) else { return nil }
        if connection == 0 {
            // 一轮会读几十个键，端口不可用时不要逐键重开。
            guard uptime >= retryAfter else { return nil }
            connection = openConnection()
            guard connection != 0 else {
                retryAfter = uptime + 1
                return nil
            }
        }

        if let cached = keyInfoCache[keyCode] {
            if let decoded = readBytes(keyCode: keyCode, info: cached) {
                return decoded
            }
            guard connection != 0 else { return nil }
            // 罕见情况下缓存失效，清掉重查一次 keyInfo
            keyInfoCache.removeValue(forKey: keyCode)
        }

        guard let info = readKeyInfo(keyCode: keyCode) else { return nil }
        keyInfoCache[keyCode] = info
        return readBytes(keyCode: keyCode, info: info)
    }

    private func readKeyInfo(keyCode: UInt32) -> CachedKeyInfo? {
        var input = KeyData()
        var output = KeyData()
        input.key = keyCode
        input.data8 = Command.readKeyInfo.rawValue
        guard call(&input, output: &output) == kIOReturnSuccess else { return nil }
        if output.result == Self.smcKeyNotFoundResult {
            if !Self.coreFanKeys.contains(keyCode) {
                missingKeys.insert(keyCode)
            }
            return nil
        }
        guard output.result == 0 else { return nil }
        let size = Int(output.keyInfo.dataSize)
        guard size > 0, size <= 32 else { return nil }
        return CachedKeyInfo(dataSize: output.keyInfo.dataSize, dataType: output.keyInfo.dataType)
    }

    private func readBytes(keyCode: UInt32, info: CachedKeyInfo) -> Double? {
        var input = KeyData()
        var output = KeyData()
        input.key = keyCode
        input.keyInfo.dataSize = info.dataSize
        input.data8 = Command.readBytes.rawValue
        guard call(&input, output: &output) == kIOReturnSuccess, output.result == 0 else { return nil }

        let size = Int(info.dataSize)
        return withUnsafeBytes(of: &output.bytes) { raw in
            Self.decode(raw, size: size, type: info.dataType)
        }
    }

    private static func decode(_ raw: UnsafeRawBufferPointer, size: Int, type: UInt32) -> Double? {
        guard size > 0 else { return nil }
        switch type {
        case DataTypeCode.ui8:
            return Double(raw[0])
        case DataTypeCode.ui16 where size >= 2:
            return Double(unsigned16(raw))
        case DataTypeCode.ui32 where size >= 4:
            return Double(unsigned32(raw))
        case DataTypeCode.sp1e where size >= 2:
            return Double(signed16(raw)) / 16_384
        case DataTypeCode.sp3c where size >= 2:
            return Double(signed16(raw)) / 4_096
        case DataTypeCode.sp4b where size >= 2:
            return Double(signed16(raw)) / 2_048
        case DataTypeCode.sp5a where size >= 2:
            return Double(signed16(raw)) / 1_024
        case DataTypeCode.sp69 where size >= 2:
            return Double(signed16(raw)) / 512
        case DataTypeCode.sp78 where size >= 2:
            return Double(signed16(raw)) / 256
        case DataTypeCode.sp87 where size >= 2:
            return Double(signed16(raw)) / 128
        case DataTypeCode.sp96 where size >= 2:
            return Double(signed16(raw)) / 64
        case DataTypeCode.spa5 where size >= 2:
            return Double(signed16(raw)) / 32
        case DataTypeCode.spb4 where size >= 2:
            return Double(signed16(raw)) / 16
        case DataTypeCode.spf0 where size >= 2:
            return Double(signed16(raw))
        case DataTypeCode.fpe2 where size >= 2:
            return Double((Int(raw[0]) << 6) + (Int(raw[1]) >> 2))
        case DataTypeCode.flt where size >= 4:
            return Double(raw.loadUnaligned(as: Float.self))
        default:
            return nil
        }
    }

    private func call(_ input: inout KeyData, output: inout KeyData) -> kern_return_t {
        var outputSize = MemoryLayout<KeyData>.stride
        let result = probes?.call(connection, input, &output) ?? IOConnectCallStructMethod(
            connection, UInt32(Command.kernelIndex.rawValue), &input, MemoryLayout<KeyData>.stride, &output, &outputSize
        )
        switch result {
        case MACH_SEND_INVALID_DEST, MACH_SEND_INVALID_RIGHT, MIG_SERVER_DIED,
             kIOReturnNoDevice, kIOReturnNotOpen, kIOReturnNotAttached, kIOReturnOffline:
            closeConnection()
            retryAfter = uptime + 1
            keyInfoCache.removeAll(keepingCapacity: true)
            missingKeys.removeAll(keepingCapacity: true)
        default:
            break
        }
        return result
    }

    private static func unsigned16(_ raw: UnsafeRawBufferPointer) -> UInt16 {
        (UInt16(raw[0]) << 8) | UInt16(raw[1])
    }

    /// The `sp*` SMC types are signed fixed-point; reading them as unsigned turns a
    /// negative reading into a very large positive one.
    private static func signed16(_ raw: UnsafeRawBufferPointer) -> Int16 {
        Int16(bitPattern: unsigned16(raw))
    }

    private static func unsigned32(_ raw: UnsafeRawBufferPointer) -> UInt32 {
        (UInt32(raw[0]) << 24)
            | (UInt32(raw[1]) << 16)
            | (UInt32(raw[2]) << 8)
            | UInt32(raw[3])
    }
}
