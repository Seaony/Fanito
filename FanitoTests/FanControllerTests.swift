import XCTest
@testable import Fanito

/// 风扇控制器的场景测试：假服务 + 临时偏好存储，不连真实服务、不碰风扇和用户设置。
/// 每个场景对应一个真实出过或审查报过的问题；重试、退避按真实的秒数等。
@MainActor
final class FanControllerTests: XCTestCase {
    /// 测试专用的偏好域，每个测试开始前清空、结束后连文件一起删掉。
    private static let suiteName = "com.seaony.FanitoTests"
    private var defaults: UserDefaults!
    private var helper: FakeHelper!
    private var service: FakeServiceManager!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: Self.suiteName)
        defaults.removePersistentDomain(forName: Self.suiteName)
        helper = FakeHelper()
        service = FakeServiceManager()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: Self.suiteName)
        // 清空后系统还会留下一个空的偏好文件
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Preferences/\(Self.suiteName).plist")
        try? FileManager.default.removeItem(at: file)
    }

    // MARK: - 启动、服务

    /// 启动恢复上次的预设，要等服务确认能连上才下发，下发覆盖所有风扇。
    func testLaunchRestoresSavedPresetOnlyAfterServiceIsVerified() async throws {
        defaults.set("preset:builtin:strong", forKey: FanPreferenceKey.lastMode)
        let verification = Gate()
        helper.buildGate = verification
        let controller = makeController()

        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        await settle()
        XCTAssertEqual(controller.serviceState, .checking)
        XCTAssertTrue(helper.writes.isEmpty, "服务确认可用前不该下发")

        verification.open()
        try await waitUntil { controller.activeMode == .preset(.builtIn(.strong)) }
        XCTAssertEqual(helper.writes.first.map { Set($0.keys) }, [0, 1])
        XCTAssertEqual(defaults.string(forKey: FanPreferenceKey.lastMode), "preset:builtin:strong")
    }

    /// 等系统批准时选的预设：提示关掉后不再弹出，批准后自动开始。
    func testChoiceMadeWhileAwaitingApprovalStartsOnceApproved() async throws {
        service.status = .requiresApproval
        let controller = makeController()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))

        controller.selectPreset(.builtIn(.quiet))
        XCTAssertEqual(controller.mode, .preset(.builtIn(.quiet)))
        XCTAssertNotNil(controller.lastError)
        XCTAssertTrue(helper.writes.isEmpty)

        controller.dismissError()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        XCTAssertNil(controller.lastError, "关掉的提示不该在下一次采样又弹出来")

        service.status = .enabled
        controller.refreshServiceStatus()
        try await waitUntil { controller.activeMode == .preset(.builtIn(.quiet)) }
        XCTAssertEqual(helper.writes.count, 1)
    }

    /// 等批准时选了手动：倒计时从真正生效时才开始，等批准和解锁的时间都不算。
    func testManualCountdownStartsWhenManualTakesEffect() async throws {
        service.status = .requiresApproval
        let controller = makeController()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))

        controller.selectManual()
        XCTAssertNil(controller.handBackDeadline, "还没生效就不该开始倒计时")

        let unlock = Gate()
        helper.writeGate = unlock
        service.status = .enabled
        controller.refreshServiceStatus()
        try await waitUntil { helper.writes.count == 1 }
        await settle()
        XCTAssertNil(controller.handBackDeadline, "写入还在解锁、没确认生效，不该开始倒计时")

        unlock.open()
        try await waitUntil { controller.activeMode == .manual }
        XCTAssertNotNil(controller.handBackDeadline)
    }

    /// 明确选了自动就马上记下，下次启动不再接管。
    func testExplicitAutomaticIsSavedImmediately() async throws {
        defaults.set("preset:builtin:strong", forKey: FanPreferenceKey.lastMode)
        service.status = .requiresApproval
        let controller = makeController()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))

        controller.selectAutomatic()
        XCTAssertEqual(defaults.string(forKey: FanPreferenceKey.lastMode), "automatic")
    }

    // MARK: - 读数不全

    /// 第一次采样少了一只风扇：等完整读数再下发，不算失败、不放弃选择。
    func testIncompleteFanSampleWaitsInsteadOfFailing() async throws {
        let controller = try await makeReadyController()
        controller.update(with: snapshot(fans: [fan(0)]))

        controller.selectPreset(.builtIn(.balanced))
        await settle()
        XCTAssertTrue(helper.writes.isEmpty, "缺风扇时不该下发")
        XCTAssertEqual(controller.mode, .preset(.builtIn(.balanced)))
        XCTAssertNil(controller.lastError)

        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        try await waitUntil { helper.writes.count == 1 }
        XCTAssertEqual(Set(helper.writes[0].keys), [0, 1])
    }

    /// 运行中某只风扇的转速范围偶尔一次没读到：不当成写入失败，「运行中」保持。
    func testOneMissedRangeReadingKeepsPresetRunning() async throws {
        let controller = try await makeReadyController()
        try await engage(controller, .builtIn(.balanced))
        let writes = helper.writes.count

        controller.update(with: snapshot(fans: [fan(0, manual: true), fan(1, manual: true, maximum: nil)]))
        await settle()
        XCTAssertEqual(controller.activeMode, .preset(.builtIn(.balanced)))
        XCTAssertEqual(helper.writes.count, writes)
        XCTAssertNil(controller.lastError)
    }

    // MARK: - 调速

    /// 改运行中预设的曲线：马上按新曲线下发。
    func testEditingRunningCurveSendsNewTargets() async throws {
        let controller = try await makeReadyController()
        try await engage(controller, .builtIn(.balanced))
        let writes = helper.writes.count

        var curve = controller.curve(for: .builtIn(.balanced))
        curve.points = curve.points.map { FanCurvePoint(id: $0.id, celsius: $0.celsius, percent: 100) }
        controller.updateCurve(curve, for: .builtIn(.balanced))

        try await waitUntil { helper.writes.count == writes + 1 }
        XCTAssertEqual(Double(helper.writes.last?[0] ?? 0), Self.maximumRPM, accuracy: 1)
        XCTAssertEqual(Double(helper.writes.last?[1] ?? 0), Self.maximumRPM, accuracy: 1)
    }

    /// 睡前刚选的预设，醒来后重新下发失败一次不放弃（按恢复策略重试）。
    func testWakeReapplyRetriesInsteadOfGivingUp() async throws {
        let controller = try await makeReadyController()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        let unlock = Gate()
        helper.writeGate = unlock
        controller.selectPreset(.builtIn(.balanced))
        try await waitUntil { helper.writes.count == 1 }

        controller.handlePowerEvent(.willSleep)
        helper.queueWrites(FakeFailure.sleeping)
        helper.writeGate = nil
        unlock.open()
        await settle()

        helper.queueWrites(FakeFailure.smc)
        controller.handlePowerEvent(.didWake(.full))
        try await waitUntil(timeout: 10) { controller.activeMode == .preset(.builtIn(.balanced)) }
        XCTAssertEqual(controller.mode, .preset(.builtIn(.balanced)))
        XCTAssertEqual(helper.writes.count, 3)
        XCTAssertNil(controller.lastError)
    }

    // MARK: - 交还

    /// 写入还卡在解锁时点「自动」：交还马上发出去，不等写入做完。
    func testHandBackPreemptsWriteStillUnlocking() async throws {
        let controller = try await makeReadyController()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        let unlock = Gate()
        helper.writeGate = unlock
        controller.selectPreset(.builtIn(.balanced))
        try await waitUntil { helper.writes.count == 1 }

        controller.selectAutomatic()
        try await waitUntil { helper.restores == 1 }

        // 服务收到交还后中止解锁，这笔写入以「中止」失败收场
        helper.queueWrites(FakeFailure.sleeping)
        unlock.open()
        try await waitUntil { !controller.isApplying }
        XCTAssertEqual(controller.activeMode, .automatic)
        XCTAssertFalse(controller.isControlling)
        XCTAssertNil(controller.lastError)
    }

    /// 交还失败：提示并按仍在 Fanito 手里显示；几秒后重试成功，提示撤掉。
    func testFailedHandBackRetriesAndClearsNotice() async throws {
        let controller = try await makeReadyController()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        controller.selectManual()
        try await waitUntil { controller.activeMode == .manual }

        helper.queueRestores(FakeFailure.handBackRefused, nil)
        controller.selectAutomatic()
        try await waitUntil { helper.restores == 1 && !controller.isApplying }
        XCTAssertNotNil(controller.lastError)
        XCTAssertTrue(controller.isControlling)

        try await waitUntil(timeout: 10) { helper.restores == 2 && !controller.isApplying }
        XCTAssertNil(controller.lastError)
        XCTAssertFalse(controller.isControlling)
    }

    /// 上次运行留下的手动：启动后交还；交还失败时不说 macOS 在调节，之后采样确认已交还就撤掉提示。
    func testLeftoverManualFromLastRunIsHandedBack() async throws {
        defaults.set(true, forKey: "fan.mayHoldFans")
        let controller = try await makeReadyController()
        helper.queueRestores(FakeFailure.handBackRefused)

        controller.update(with: snapshot(fans: [fan(0, manual: true), fan(1, manual: true)], forceTest: true))
        try await waitUntil { helper.restores == 1 && !controller.isApplying }
        XCTAssertTrue(controller.isControlling, "没交还成功时不能说 macOS 在调节")
        XCTAssertNotNil(controller.lastError)

        controller.update(with: snapshot(fans: [fan(0), fan(1)], forceTest: false))
        try await waitUntil(timeout: 10) { !controller.isControlling }
        XCTAssertNil(controller.lastError)
        XCTAssertFalse(defaults.bool(forKey: "fan.mayHoldFans"))
    }

    /// 手动倒计时中服务被关、风扇被交还：倒计时暂停，服务恢复后接着剩余时间走，不丢掉手动。
    func testManualCountdownPausesWhileServiceIsOff() async throws {
        let controller = try await makeReadyController()
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        controller.selectManual()
        try await waitUntil { controller.activeMode == .manual }
        // 先走掉一段，重新计满和接着走才分得出来
        try await Task.sleep(for: .milliseconds(1500))
        let remainingBeforePause = try XCTUnwrap(controller.handBackDeadline).timeIntervalSinceNow

        service.status = .requiresApproval
        controller.refreshServiceStatus()
        controller.update(with: snapshot(fans: [fan(0), fan(1)], forceTest: false))
        XCTAssertNil(controller.handBackDeadline, "风扇已交还，倒计时应暂停")
        XCTAssertEqual(controller.mode, .manual)
        // 服务关着的这段不该算进手动时长
        try await Task.sleep(for: .milliseconds(1500))

        service.status = .enabled
        controller.refreshServiceStatus()
        try await waitUntil { controller.activeMode == .manual && controller.handBackDeadline != nil }
        let remainingAfterResume = try XCTUnwrap(controller.handBackDeadline).timeIntervalSinceNow
        XCTAssertEqual(remainingAfterResume, remainingBeforePause, accuracy: 0.5, "应接着暂停前的剩余时间走")
    }

    /// 正常退出：交还成功后放行。
    func testQuitHandsBackBeforeTerminating() async throws {
        let controller = try await makeReadyController()
        try await engage(controller, .builtIn(.balanced))

        var shouldQuit: Bool?
        controller.handBackBeforeQuit(isSystemShutdown: false) { shouldQuit = $0 }
        try await waitUntil { shouldQuit != nil }
        XCTAssertEqual(shouldQuit, true)
        XCTAssertEqual(helper.restores, 1)
        XCTAssertFalse(controller.isControlling)
    }

    // MARK: - 工具

    private static let minimumRPM = 1200.0
    private static let maximumRPM = 5000.0

    private func makeController() -> FanController {
        FanController(helper: helper, serviceManager: service, defaults: defaults)
    }

    private func makeReadyController() async throws -> FanController {
        let controller = makeController()
        try await waitUntil { controller.serviceState == .ready }
        return controller
    }

    /// 选一个预设并等它生效；之后的采样读到风扇在手动。
    private func engage(_ controller: FanController, _ id: CoolingPresetID) async throws {
        controller.update(with: snapshot(fans: [fan(0), fan(1)]))
        controller.selectPreset(id)
        try await waitUntil { controller.activeMode == .preset(id) }
        controller.update(with: snapshot(fans: [fan(0, manual: true), fan(1, manual: true)], forceTest: true))
    }

    private func fan(_ index: Int, manual: Bool? = false, maximum: Double? = maximumRPM) -> FanUsage {
        FanUsage(
            index: index, name: "Fan \(index + 1)", revolutionsPerMinute: 2000,
            minimumRPM: Self.minimumRPM, maximumRPM: maximum, targetRPM: 2000, isManual: manual
        )
    }

    private func snapshot(fans: [FanUsage], celsius: Double = 50, forceTest: Bool? = false) -> SystemSnapshot {
        var snapshot = SystemSnapshot()
        snapshot.power.cpuTemperatureCelsius = celsius
        snapshot.power.gpuTemperatureCelsius = celsius
        snapshot.power.fans = fans
        snapshot.power.reportedFanCount = 2
        snapshot.power.fanForceTestSet = forceTest
        return snapshot
    }

    private struct WaitTimedOut: Error {}

    /// 等条件满足；超时记一条失败并结束当前测试，后面的断言不再跑（免得越界崩掉整个测试进程）。
    private func waitUntil(
        timeout: TimeInterval = 3,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() >= deadline {
                XCTFail("条件在 \(timeout) 秒内没有满足", file: file, line: line)
                throw WaitTimedOut()
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// 等在途的回调跑完，用来确认某件事没有发生。
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(300))
    }
}
