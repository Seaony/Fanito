import Foundation
import IOKit

// 模拟升级替换旧 App，启动后再读原签名会失败。
enum OwnCodeSignature {
    static var team: String?
    static func teamIdentifier() -> String? { team }
}

// 只在服务的硬件队列里操作，测试等待回调或同步退出后再读结果。
private final class FakeStore: SMCKeyStore {
    var modes: [UInt8]
    var targets: [Float]
    var writes: [String] = []
    var failSecondTarget = false
    var refuseSecondRelease = false
    var refuseForceTestClear = false
    var legacyMask: UInt8?
    var forceTest: UInt8 = 0
    var restores = 0
    var stuckUnlock = false
    var failNextCount = false
    let unlocking = DispatchSemaphore(value: 0)

    init(fanCount: Int = 1) {
        modes = Array(repeating: 0, count: fanCount)
        targets = Array(repeating: 0, count: fanCount)
    }

    func service() -> FanitoHelperService {
        FanitoHelperService(makeDriver: { abort in
            FanHardwareDriver(store: self, unlockTiming: .init(
                settle: 0, deadline: 1, pollInterval: 0.005, releaseDeadline: 0.025
            ), abort: abort)
        })
    }

    func read(_ name: String) throws -> FanitoSMCValue {
        var value = FanitoSMCValue()
        value.data_size = 1
        if let legacyMask {
            switch name {
            case "F0md", "F0Md", "Ftst": throw FanHardwareError.operation(name, FanHardwareError.keyNotFoundCode)
            case "FS! ":
                value.data_size = 2
                value.bytes.1 = legacyMask
                return value
            default: break
            }
        }
        switch name {
        case "FNum":
            if failNextCount {
                failNextCount = false
                throw FanHardwareError.invalidValue(name)
            }
            value.bytes.0 = UInt8(modes.count)
        case "F0md": value.bytes.0 = modes[0]
        case "F1md": value.bytes.0 = modes[1]
        case "Ftst": value.bytes.0 = forceTest
        // 两种常见固件格式分别模拟在不同风扇上，并给它们不同的转速范围。
        case "F0Mn", "F0Mx", "F0Tg":
            value.data_size = 2
            let raw = UInt16((name == "F0Mn" ? 1200 : name == "F0Mx" ? 5000 : targets[0]) * 4)
            value.bytes.0 = UInt8(raw >> 8)
            value.bytes.1 = UInt8(raw & 0xff)
        case "F1Mn", "F1Mx", "F1Tg":
            value.data_size = 4
            let rpm: Float = name == "F1Mn" ? 1800 : name == "F1Mx" ? 5700 : targets[1]
            withUnsafeMutableBytes(of: &value.bytes) { $0.storeBytes(of: rpm, as: Float.self) }
        default: throw FanHardwareError.invalidValue(name)
        }
        return value
    }

    func write(_ name: String, _ value: FanitoSMCValue) throws {
        writes.append(name)
        switch name {
        case "FS! ": legacyMask = value.bytes.1
        case "Ftst":
            if value.bytes.0 == 0, refuseForceTestClear { return }
            forceTest = value.bytes.0
        case "F0md", "F1md":
            if value.bytes.0 == 1, stuckUnlock {
                unlocking.signal()
                return
            }
            if name == "F1md", value.bytes.0 == 0, refuseSecondRelease { return }
            modes[name == "F0md" ? 0 : 1] = value.bytes.0
            if value.bytes.0 == 0 { restores += 1 }
        case "F0Tg":
            targets[0] = Float(value.bytes.0) * 64 + Float(value.bytes.1) / 4
        case "F1Tg":
            if failSecondTarget {
                failSecondTarget = false
                throw FanHardwareError.operation(name, 0x10082)
            }
            targets[1] = withUnsafeBytes(of: value.bytes) { $0.loadUnaligned(as: Float.self) }
        default: throw FanHardwareError.invalidValue(name)
        }
    }
}

@main
private enum HelperShutdownTests {
    private static func check(_ condition: Bool, _ message: String, line: Int = #line) {
        if !condition {
            print("第 \(line) 行失败：\(message)")
            exit(1)
        }
    }

    private static func expect(
        _ error: HelperControlFailure.Code? = nil, fan: Int? = nil, key: String? = nil, line: Int = #line,
        _ request: (@escaping @Sendable (Bool, String?) -> Void) -> Void
    ) {
        let done = DispatchSemaphore(value: 0)
        request { ok, reply in
            let failure = reply.flatMap(HelperControlFailure.decode)
            check(ok == (error == nil) && failure?.code == error && failure?.fanIndex == fan && failure?.smcKey == key,
                  "服务回复与预期不符，\(reply ?? "无错误消息")", line: line)
            done.signal()
        }
        check(done.wait(timeout: .now() + 2) == .success, "服务回复超时", line: line)
    }

    static func main() {
        let tests = [
            testSignatureAtLaunch, testReconnect, testRejectedBatches, testLimits, testPartialFailure, testRefusedRelease,
            testStuckForceTest, testLegacyMask, testDisconnect, testSleepAndWake, testShutdown,
        ]
        for test in tests { test() }
        print("控制服务假驱动测试通过，共 \(tests.count) 组场景")
    }

    private static func testSignatureAtLaunch() {
        OwnCodeSignature.team = "TESTTEAM01"
        let service = FakeStore().service()
        OwnCodeSignature.team = nil
        let listener = NSXPCListener.anonymous()
        let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
        defer { connection.invalidate() }
        check(service.listener(listener, shouldAcceptNewConnection: connection), "覆盖更新后仍应能设置原团队的签名要求")
        let unsigned = FakeStore().service()
        let rejected = NSXPCConnection(listenerEndpoint: listener.endpoint)
        defer { rejected.invalidate() }
        check(!unsigned.listener(listener, shouldAcceptNewConnection: rejected), "启动时没有签名团队应拒绝连接")
    }

    private static func testReconnect() {
        for code in [
            MACH_SEND_INVALID_DEST, MACH_SEND_INVALID_RIGHT, MIG_SERVER_DIED,
            kIOReturnNoDevice, kIOReturnNotOpen, kIOReturnNotAttached, kIOReturnOffline,
        ] {
            var calls = 0
            var reopens = 0
            let result = AppleSMCKeyStore.reconnecting({
                calls += 1
                return calls == 1 ? code : 0
            }, reopen: {
                reopens += 1
                return 0
            })
            check(result == 0 && calls == 2 && reopens == 1, "断连错误 \(code) 应重连并重试一次")
        }
        for code in [kIOReturnBusy, FanHardwareError.keyNotFoundCode, 0x10082] {
            var reopens = 0
            let result = AppleSMCKeyStore.reconnecting({ code }, reopen: {
                reopens += 1
                return 0
            })
            check(result == code && reopens == 0, "非断连错误 \(code) 不应重连")
        }
    }

    private static func testRejectedBatches() {
        let store = FakeStore(fanCount: 2)
        let service = store.service()
        let invalid: [([Int], [Float])] = [
            ([0], [2000]), ([0, 2], [2000, 2100]), ([0, 0], [2000, 2100]), ([0, 1], [2000]),
            ([0, 1], [.nan, 2100]), ([0, 1], [2000, .infinity]), ([0, 1], [2000, -1]),
        ]
        for (indexes, rpms) in invalid {
            expect(.invalidRequest) { service.setFanTargets(indexes, rpms: rpms, reply: $0) }
        }
        check(store.writes.isEmpty, "无效请求不能触发任何硬件写入")
    }

    private static func testLimits() {
        let store = FakeStore(fanCount: 2)
        let service = store.service()
        expect { service.setFanTargets([1, 0], rpms: [8000, 0], reply: $0) }
        check(store.modes == [1, 1] && store.forceTest == 1, "未接管全部风扇")
        check(store.targets == [1200, 5700], "反向传入的目标应按各自转速范围限幅")
        expect { service.setFanTargets([0, 1], rpms: [8000, 0], reply: $0) }
        check(store.targets == [5000, 1800], "两台风扇不能共用同一范围")
        expect { service.setFanTargets([0, 1], rpms: [2800.25, 3200.5], reply: $0) }
        check(store.targets == [2800.25, 3200.5], "正常目标在编码时丢失精度")
        check(store.writes.filter { $0 == "Ftst" }.count == 1, "解锁后不应重复置位 Ftst")
    }

    private static func testPartialFailure() {
        let store = FakeStore(fanCount: 2)
        store.failSecondTarget = true
        let service = store.service()
        expect(.smcOperationFailed, key: "F1Tg") { service.setFanTargets([0, 1], rpms: [3000, 3500], reply: $0) }
        check(store.writes.filter { $0 == "F0Tg" }.count == 2, "首台风扇应经历写入和回滚")
        check(store.modes == [0, 0] && store.forceTest == 0 && store.targets == [0, 0], "第二台失败后未整机回滚")
    }

    private static func testRefusedRelease() {
        let store = FakeStore(fanCount: 2)
        let service = store.service()
        expect { service.setFanTargets([0, 1], rpms: [2800, 4800], reply: $0) }
        // 模式写入返回成功，但读回时第二台仍在手动。
        store.refuseSecondRelease = true
        expect(.handBackRefused, fan: 1, service.restoreAutomatic)
        check(store.modes == [0, 1] && store.targets == [0, 4800], "未确认交还的风扇必须保留原目标")
        store.refuseSecondRelease = false
        expect { service.restoreAutomatic(reply: $0) }
        check(store.modes == [0, 0] && store.targets == [0, 0], "硬件恢复后应能再次交还")
    }

    private static func testStuckForceTest() {
        let store = FakeStore()
        let service = store.service()
        expect { service.setFanTargets([0], rpms: [2500], reply: $0) }
        store.refuseForceTestClear = true
        expect(.handBackRefused, key: "Ftst", service.restoreAutomatic)
        check(store.modes == [0] && store.forceTest == 1, "模式已退回自动，Ftst 仍需重试")
        store.refuseForceTestClear = false
        service.prepareForSleep()
        check(store.forceTest == 0, "交还失败后睡前应再次清理 Ftst")
    }

    private static func testLegacyMask() {
        let store = FakeStore(fanCount: 2)
        store.legacyMask = 0
        let service = store.service()
        expect { service.setFanTargets([0, 1], rpms: [2000, 3200], reply: $0) }
        check(store.legacyMask == 3 && store.targets == [2000, 3200], "第二台风扇的强制位不能覆盖第一台")
        expect { service.restoreAutomatic(reply: $0) }
        check(store.legacyMask == 0 && store.targets == [0, 0], "旧机型交还应清除全部强制位和目标")
    }

    private static func testDisconnect() {
        let store = FakeStore()
        let service = store.service()
        expect { service.setFanTargets([0], rpms: [2400], reply: $0) }
        // 直接调用时登记的控制者为服务自身。下一次请求完成后，前一条断线处理必已出队。
        service.clientDidDisconnect(ObjectIdentifier(service))
        expect { service.setFanTargets([0], rpms: [3600], reply: $0) }
        check(store.restores == 1 && store.targets == [3600], "控制者断开应先交还，再执行新连接的目标")
    }

    private static func testSleepAndWake() {
        let store = FakeStore()
        let service = store.service()
        expect { service.setFanTargets([0], rpms: [3200], reply: $0) }
        service.prepareForSleep()
        check(store.modes == [0] && store.forceTest == 0 && store.targets == [0], "睡前未交还")
        let before = store.writes
        expect(.systemSleeping) { service.setFanTargets([0], rpms: [2800], reply: $0) }
        check(store.writes == before, "睡眠期间不应接管")
        service.systemDidWake()
        expect { service.setFanTargets([0], rpms: [2600], reply: $0) }
        check(store.modes == [1] && store.targets == [2600], "唤醒后应执行新目标")
    }

    private static func testShutdown() {
        for scenario in ["接管中", "已交还", "首次交还失败", "解锁中"] {
            let store = FakeStore()
            store.stuckUnlock = scenario == "解锁中"
            let service = store.service()
            let interrupted = DispatchSemaphore(value: 0)
            if store.stuckUnlock {
                service.setFanTargets([0], rpms: [2500]) { ok, reply in
                    if !ok, let reply, HelperControlFailure.decode(reply: reply)?.code == .systemSleeping {
                        interrupted.signal()
                    }
                }
                check(store.unlocking.wait(timeout: .now() + 2) == .success, "未进入解锁流程")
            } else {
                expect { service.setFanTargets([0], rpms: [2500], reply: $0) }
            }
            if scenario == "已交还" { expect { service.restoreAutomatic(reply: $0) } }
            if scenario == "首次交还失败" { store.failNextCount = true }
            service.restoreForShutdown()
            if store.stuckUnlock {
                check(interrupted.wait(timeout: .now()) == .success, "退出时应中止解锁，不能等到超时")
            }
            check(store.restores == 1, "\(scenario)共交还 \(store.restores) 次，应为 1 次")
            check(store.modes == [0] && store.forceTest == 0, "\(scenario)未交还")
            let rejected = DispatchSemaphore(value: 0)
            service.setFanTargets([0], rpms: [2500]) { ok, _ in if !ok { rejected.signal() } }
            check(rejected.wait(timeout: .now() + 0.3) == .success, "退出后应拒绝接管")
        }
    }
}
