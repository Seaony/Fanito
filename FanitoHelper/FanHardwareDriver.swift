import Foundation
import os

enum FanHardwareError: LocalizedError {
    case unavailable(Int32)
    case operation(String, Int32)
    case invalidValue(String)
    case unlockTimeout(Int)
    case modeKeyMissing
    /// 解锁被睡眠打断，要让交还赶在系统睡眠期限内执行。
    case interrupted

    // 服务不做本地化：App 按错误码显示自己语言的文案，这里的英文只是兜底。
    var errorDescription: String? {
        switch self {
        case .unavailable(let code):
            "Unable to connect to AppleSMC with privileges (\(code))"
        case .operation(let key, let code):
            "SMC operation \(key) failed (\(code))"
        case .invalidValue(let key):
            "SMC key \(key) returned invalid data"
        case .unlockTimeout(let fan):
            "Timed out unlocking system mode for fan \(fan + 1)"
        case .modeKeyMissing:
            "This Mac's SMC has no fan mode key (F0Md/F0md/FS!), so manual fan control is unavailable"
        case .interrupted:
            "The fan unlock was interrupted because the Mac is going to sleep"
        }
    }
}

extension FanHardwareError {
    /// AppleSMC 的「键不存在」（0x84），桥接层返回的形式。
    static let keyNotFoundCode: Int32 = 0x10084

    /// SMC 明确回答键不存在，而不是没答上。
    var isKeyNotFound: Bool {
        if case .operation(_, Self.keyNotFoundCode) = self { return true }
        return false
    }

    /// 发给 App 的结构化形式：只含固定错误码、SMC 键名和数字。
    func controlFailure(durationMS: Int? = nil) -> HelperControlFailure {
        let message = errorDescription ?? ""
        switch self {
        case .unavailable(let code):
            return HelperControlFailure(code: .smcConnectionFailed, resultCode: code, durationMS: durationMS, message: message)
        case .operation(let key, let code):
            return HelperControlFailure(code: .smcOperationFailed, smcKey: key, resultCode: code,
                                        durationMS: durationMS, message: message)
        case .invalidValue(let key):
            return HelperControlFailure(code: .smcInvalidValue, smcKey: key, durationMS: durationMS, message: message)
        case .unlockTimeout(let fan):
            return HelperControlFailure(code: .unlockTimeout, fanIndex: fan, durationMS: durationMS, message: message)
        case .modeKeyMissing:
            return HelperControlFailure(code: .modeKeyMissing, durationMS: durationMS, message: message)
        case .interrupted:
            return HelperControlFailure(code: .systemSleeping, durationMS: durationMS, message: message)
        }
    }
}

/// SMC 键的原始读写。服务通过它访问 AppleSMC。
protocol SMCKeyStore: AnyObject {
    func read(_ name: String) throws -> FanitoSMCValue
    func write(_ name: String, _ value: FanitoSMCValue) throws
}

final class AppleSMCKeyStore: SMCKeyStore {
    init() throws {
        let result = fanito_smc_open()
        guard result == 0 else { throw FanHardwareError.unavailable(result) }
    }

    deinit {
        fanito_smc_close()
    }

    func read(_ name: String) throws -> FanitoSMCValue {
        var value = FanitoSMCValue()
        let result = Self.reconnecting({ fanito_smc_read(Self.key(name), &value) }, reopen: fanito_smc_reopen)
        guard result == 0 else { throw FanHardwareError.operation(name, result) }
        return value
    }

    func write(_ name: String, _ value: FanitoSMCValue) throws {
        var value = value
        let result = Self.reconnecting({ fanito_smc_write(Self.key(name), &value) }, reopen: fanito_smc_reopen)
        guard result == 0 else { throw FanHardwareError.operation(name, result) }
    }

    /// 服务整个生命周期只用一个连接。AppleSMC 把它断开后，之后每次调用都会同样失败，
    /// 所以重开一次再重试。读和风扇写都是幂等的。
    static func reconnecting(_ call: () -> Int32, reopen: () -> Int32) -> Int32 {
        let result = call()
        guard isConnectionLost(result), reopen() == 0 else { return result }
        return call()
    }

    /// 表示连接本身没了、而不是 SMC 拒绝的返回码。
    static func isConnectionLost(_ code: Int32) -> Bool {
        connectionLostCodes.contains(UInt32(bitPattern: code))
    }

    private static let connectionLostCodes: Set<UInt32> = [
        0x1000_0003, // MACH_SEND_INVALID_DEST：端口已失效
        0x1000_0007, // MACH_SEND_INVALID_RIGHT
        UInt32(bitPattern: -308), // MIG_SERVER_DIED
        0xE000_02C0, // kIOReturnNoDevice
        0xE000_02CD, // kIOReturnNotOpen，桥接层没有连接时也返回它
        0xE000_02D9, // kIOReturnNotAttached
        0xE000_02E8, // kIOReturnOffline
    ]

    private static func key(_ string: String) -> UInt32 {
        string.utf8.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

/// 线程安全的「中止解锁」标志：睡眠前由别的线程置位，解锁轮询每次循环检查。
final class UnlockAbort: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isSet: Bool {
        lock.lock(); defer { lock.unlock() }
        return flag
    }

    func set(_ value: Bool) {
        lock.lock(); flag = value; lock.unlock()
    }
}

/// 一个风扇写入前需要的硬件参数。
struct HardwareFanLimits {
    let index: Int
    let minimum: Float
    let maximum: Float
}

/// 仅 root 可用的风扇控制。
///
/// 模式键探测、Float32 编码和 Ftst 解锁重试按业内已验证的做法实现。
final class FanHardwareDriver {
    private static let log = Logger(subsystem: FanitoService.helperBundleID, category: "driver")

    /// 这台 Mac 切换风扇「系统 / 手动」控制的方式。
    private enum ModeControl: Equatable {
        /// Apple 芯片和较新的 Intel：每个风扇一个模式字节（`F0Md` / `F0md`）。
        case perFan(String)
        /// 较老的 Intel：`FS! ` 是位掩码，第 N 位为 1 表示第 N 个风扇强制手动。
        case forceMask
    }

    /// 等待 `Ftst` 解锁风扇模式键的时间。
    struct UnlockTiming {
        var settle: TimeInterval
        var deadline: TimeInterval
        var pollInterval: TimeInterval

        static let hardware = UnlockTiming(
            settle: FanControlTiming.manualModeUnlockSettle,
            deadline: FanControlTiming.manualModeUnlockDeadline,
            pollInterval: 0.1
        )
    }

    static let forceMaskKey = "FS! "
    private static let perFanFormats = ["F%dmd", "F%dMd"]
    private let store: SMCKeyStore
    private let unlockTiming: UnlockTiming
    /// 驱动打开时探测，常常是唤醒后几秒、SMC 还很慢的时候。只保留找到的键；
    /// 探测失败会在下一次请求时重试，不会一直坏到服务重启。
    private var probedModeControl: ModeControl?
    private var probedForceTest = false

    private let abort: UnlockAbort

    convenience init(abort: UnlockAbort = UnlockAbort()) throws {
        try self.init(store: AppleSMCKeyStore(), abort: abort)
    }

    init(store: SMCKeyStore, unlockTiming: UnlockTiming = .hardware, abort: UnlockAbort = UnlockAbort()) {
        self.store = store
        self.unlockTiming = unlockTiming
        self.abort = abort
        probedModeControl = try? FanHardwareDriver.detectModeControl(in: store)
        _ = probeForceTest()
    }

    /// 只有 SMC 明确说所有模式键都不存在时才返回 nil；其他读取失败都会抛出，
    /// 这样一次慢回答不会被当成永久限制。
    private func modeControl() throws -> ModeControl? {
        if let probedModeControl { return probedModeControl }
        probedModeControl = try Self.detectModeControl(in: store)
        return probedModeControl
    }

    /// 反复读 `Ftst`，直到找到过一次为止。M3 / M4 需要它解锁，是否需要由运行时探测决定。
    private func probeForceTest() -> Bool {
        if !probedForceTest {
            probedForceTest = (try? store.read("Ftst")) != nil
        }
        return probedForceTest
    }

    deinit {
        // 交还系统策略比保留手动预设更重要。这之后 store 才会关闭 SMC 连接。
        try? restoreAutomatic()
    }

    private func fanCount() throws -> Int {
        let countValue = try store.read("FNum")
        let count = Int(Self.bytes(of: countValue).first ?? 0)
        guard (1...FanControlTiming.maximumFanCount).contains(count) else {
            throw FanHardwareError.invalidValue("FNum")
        }
        return count
    }

    /// 读取指定风扇的最低 / 最高转速；序号超出风扇数量时抛错。
    func limits(of indexes: [Int]) throws -> [HardwareFanLimits] {
        let count = try fanCount()
        return try indexes.map { index in
            guard (0..<count).contains(index) else { throw FanHardwareError.invalidValue("F\(index)Mn") }
            return HardwareFanLimits(
                index: index,
                minimum: try readFloat("F\(index)Mn"),
                maximum: try readFloat("F\(index)Mx")
            )
        }
    }

    /// 按风扇下发目标转速：每个风扇切到手动并写入（限制在它自己的最低 / 最高转速内）。
    func setTargets(_ rpmByFan: [Int: Float]) throws {
        let limits = try limits(of: rpmByFan.keys.sorted())
        do {
            for fan in limits {
                let rpm = rpmByFan[fan.index] ?? fan.minimum
                try enableManualMode(fan: fan.index)
                try writeFloat("F\(fan.index)Tg", value: min(max(rpm, fan.minimum), fan.maximum))
            }
        } catch {
            // 多个风扇只切了一半不安全，整机回滚。
            try? restoreAutomatic()
            throw error
        }
    }

    func restoreAutomatic() throws {
        let count = try fanCount()

        var errors = FirstError()
        let (modes, modesAreGuessed) = restorableModes(&errors)
        // Intel 老机型：先释放 FS! 强制位；下面读回确认该位已清才把目标清零，
        // 释放失败就保留原目标，不然风扇还被强制手动、目标却是 0，会停转。
        if modes.contains(.forceMask) {
            errors.record(reported: !modesAreGuessed) { try writeBytes(Self.forceMaskKey, bytes: [0, 0]) }
        }
        // 已知模式键拒绝写 0 的风扇，保持目标不变，等 Ftst 清掉后再处理。
        var refused: [Int: Error] = [:]
        for index in 0..<count {
            let writeError = clearPerFanModes(of: index, in: modes)
            // 只有读回确认该风扇已退出手动才把目标清零：模式键探测失败时的键是猜的，
            // 写入「成功」或被吞掉都不等于已经交还，目标清零会让仍在手动的风扇停转。
            if exitedManual(fan: index, modes: modes) {
                errors.record { try writeFloat("F\(index)Tg", value: 0) }
            } else if let writeError, !modesAreGuessed {
                refused[index] = writeError
            } else {
                errors.note(writeError ?? FanHardwareError.invalidValue("F\(index)Md"))
            }
        }
        if probeForceTest() {
            errors.record { try writeBytes("Ftst", bytes: [0]) }
        }
        if let error = handBackRefusedFans(refused, modes: modes) {
            errors.note(error)
        }
        if let error = errors.first { throw error }
    }

    /// 记下第一个失败，同时让交还流程的其余步骤继续跑。
    private struct FirstError {
        private(set) var first: Error?

        mutating func record(reported: Bool = true, _ step: () throws -> Void) {
            do {
                try step()
            } catch {
                if reported { note(error) }
            }
        }

        mutating func note(_ error: Error) {
            if first == nil { first = error }
        }
    }

    /// 探测到的模式控制方式；探测失败时返回所有可能的键，
    /// 这台 Mac 没有的键写入会无害地失败，也不上报。
    private func restorableModes(_ errors: inout FirstError) -> (modes: [ModeControl], guessed: Bool) {
        do {
            return (try modeControl().map { [$0] } ?? [], false)
        } catch {
            errors.note(error)
            return (Self.perFanFormats.map(ModeControl.perFan) + [.forceMask], true)
        }
    }

    /// 读回确认这个风扇已不在手动：模式键是 0 或 3，或 `FS!` 的对应位已清。
    /// 一个键都读不到时无法确认，按未退出处理；这台机器本来就没有模式键时没有手动可退。
    private func exitedManual(fan index: Int, modes: [ModeControl]) -> Bool {
        if modes.isEmpty { return true }
        var sawKey = false
        for mode in modes {
            switch mode {
            case .perFan(let format):
                guard let value = try? store.read(String(format: format, index)) else { continue }
                sawKey = true
                if !Self.macOSHoldsFan(mode: Self.bytes(of: value).first) { return false }
            case .forceMask:
                guard let value = try? store.read(Self.forceMaskKey) else { continue }
                sawKey = true
                if Self.forceMask(from: value) & (1 << UInt16(index)) != 0 { return false }
            }
        }
        return sawKey
    }

    /// 给每个风扇的模式键写 0，返回最后一次被拒绝的错误。
    private func clearPerFanModes(of index: Int, in modes: [ModeControl]) -> Error? {
        var refusal: Error?
        for case .perFan(let format) in modes {
            do {
                try writeBytes(String(format: format, index), bytes: [0])
            } catch {
                refusal = error
            }
        }
        return refusal
    }

    /// 有些 SMC 在 `Ftst` 还置位时拒绝把模式写回 0。`Ftst` 清掉后，macOS 可能已经接管，
    /// 或者写入能成功。模式 0（自动）和模式 3（macOS 已经持有风扇时报告的系统状态）都算已交还；
    /// 其他仍拒绝写 0 的模式把风扇定在最低转速，绝不留在目标 0，否则不管多热风扇都不转。
    private func handBackRefusedFans(_ refused: [Int: Error], modes: [ModeControl]) -> Error? {
        guard !refused.isEmpty, case .perFan(let format)? = modes.first else { return nil }
        Thread.sleep(forTimeInterval: unlockTiming.settle)
        var firstError: Error?
        for (index, error) in refused.sorted(by: { $0.key < $1.key }) {
            let key = String(format: format, index)
            let mode = (try? store.read(key)).flatMap { Self.bytes(of: $0).first }
            let released = Self.macOSHoldsFan(mode: mode)
                || (try? writeBytes(key, bytes: [0])) != nil
            if released {
                try? writeFloat("F\(index)Tg", value: 0)
                Self.log.notice("Fan \(index) went back to macOS once Ftst was cleared")
                continue
            }
            if firstError == nil { firstError = error }
            if let minimum = try? readFloat("F\(index)Mn") {
                try? writeFloat("F\(index)Tg", value: minimum)
            }
            Self.log.error("Fan \(index) stayed in manual mode; holding it at its minimum")
        }
        return firstError
    }

    /// 模式 0 是自动；模式 3 是 Apple 芯片上 macOS 持有风扇时的系统状态；
    /// 模式 1 是手动，模式 2 是旧机型的强制值，都不算已交还。
    private static func macOSHoldsFan(mode: UInt8?) -> Bool {
        mode == 0 || mode == 3
    }

    private func enableManualMode(fan index: Int) throws {
        guard let modeControl = try self.modeControl() else { throw FanHardwareError.modeKeyMissing }
        if case .forceMask = modeControl {
            try setMode(fan: index, manual: true)
            return
        }
        let key = modeKey(index, in: modeControl) ?? ""
        // 记下第一次模式写入的真实 SMC 错误：没有 Ftst 可用时原样报给 App（0x10082 等才识别得出被锁定）
        let firstError: Error
        do {
            try writeBytes(key, bytes: [1])
            return
        } catch {
            firstError = error
        }
        guard probeForceTest() else { throw firstError }

        let unlockStart = Date()
        try writeBytes("Ftst", bytes: [1])
        Thread.sleep(forTimeInterval: unlockTiming.settle)

        let deadline = Date().addingTimeInterval(unlockTiming.deadline)
        while Date() < deadline {
            // 睡眠前被要求中止：马上放弃，让交还排在睡眠期限内
            if abort.isSet { throw FanHardwareError.interrupted }
            if (try? writeBytes(key, bytes: [1])) != nil {
                let elapsed = Date().timeIntervalSince(unlockStart)
                Self.log.notice("Fan \(index) manual mode needed Ftst unlock: \(elapsed, format: .fixed(precision: 2))s")
                return
            }
            Thread.sleep(forTimeInterval: unlockTiming.pollInterval)
        }
        Self.log.error("Fan \(index) manual mode unlock timed out")
        throw FanHardwareError.unlockTimeout(index)
    }

    private func modeKey(_ index: Int, in modeControl: ModeControl?) -> String? {
        guard case .perFan(let format) = modeControl else { return nil }
        return String(format: format, index)
    }

    private func setMode(fan index: Int, manual: Bool) throws {
        let modeControl = try self.modeControl()
        switch modeControl {
        case .perFan:
            try writeBytes(modeKey(index, in: modeControl) ?? "", bytes: [manual ? 1 : 0])
        case .forceMask:
            var mask = Self.forceMask(from: try store.read(Self.forceMaskKey))
            let bit = UInt16(1) << UInt16(index)
            mask = manual ? (mask | bit) : (mask & ~bit)
            try writeBytes(Self.forceMaskKey, bytes: [UInt8(mask >> 8), UInt8(mask & 0xff)])
        case nil:
            throw FanHardwareError.modeKeyMissing
        }
    }

    private static func forceMask(from value: FanitoSMCValue) -> UInt16 {
        let raw = bytes(of: value)
        guard raw.count >= 2 else { return UInt16(raw.first ?? 0) }
        return UInt16(raw[0]) << 8 | UInt16(raw[1])
    }

    /// SMC 说所有候选键都不存在时返回 nil；其他失败原样抛出，
    /// 因为它们说明不了键存不存在。
    private static func detectModeControl(in store: SMCKeyStore) throws -> ModeControl? {
        var unanswered: Error?
        func exists(_ key: String) -> Bool {
            do {
                _ = try store.read(key)
                return true
            } catch {
                if (error as? FanHardwareError)?.isKeyNotFound != true, unanswered == nil { unanswered = error }
                return false
            }
        }
        for format in perFanFormats where exists(String(format: format, 0)) {
            return .perFan(format)
        }
        if exists(forceMaskKey) {
            return .forceMask
        }
        if let unanswered {
            log.error("Fan mode key probe failed; will probe again: \(unanswered.localizedDescription, privacy: .public)")
            throw unanswered
        }
        log.error("No fan mode key (F0md/F0Md/FS!) found in SMC")
        return nil
    }

    private static func bytes(of value: FanitoSMCValue) -> [UInt8] {
        withUnsafeBytes(of: value.bytes) {
            Array($0.prefix(Int(min(value.data_size, 32))))
        }
    }

    /// 读 `flt `（4 字节，原生字节序）或 `fpe2`（2 字节定点，2 位小数）。
    private func readFloat(_ name: String) throws -> Float {
        let value = try store.read(name)
        let raw = Self.bytes(of: value)
        if value.data_size == 4, raw.count >= 4 {
            return raw.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
        }
        if value.data_size == 2, raw.count >= 2 {
            return Float(UInt16(raw[0]) << 8 | UInt16(raw[1])) / 4
        }
        throw FanHardwareError.invalidValue(name)
    }

    private func writeFloat(_ name: String, value: Float) throws {
        // 读到的 Mn / Mx 是垃圾值时不能进 UInt16(_:)，NaN 或溢出会直接崩。
        guard value.isFinite, (0...16_383).contains(value) else { throw FanHardwareError.invalidValue(name) }
        let metadata = try store.read(name)
        let encoded: [UInt8]
        if metadata.data_size == 4 {
            encoded = withUnsafeBytes(of: value) { Array($0) }
        } else if metadata.data_size == 2 {
            let raw = UInt16(max(0, value) * 4)
            encoded = [UInt8(raw >> 8), UInt8(raw & 0xff)]
        } else {
            throw FanHardwareError.invalidValue(name)
        }
        try write(name, metadata: metadata, bytes: encoded)
    }

    private func writeBytes(_ name: String, bytes: [UInt8]) throws {
        let metadata = try store.read(name)
        try write(name, metadata: metadata, bytes: bytes)
    }

    private func write(
        _ name: String,
        metadata: FanitoSMCValue,
        bytes: [UInt8]
    ) throws {
        var value = metadata
        withUnsafeMutableBytes(of: &value.bytes) { buffer in
            buffer.initializeMemory(as: UInt8.self, repeating: 0)
            for (index, byte) in bytes.prefix(Int(value.data_size)).enumerated() {
                buffer[index] = byte
            }
        }
        try store.write(name, value)
    }
}
