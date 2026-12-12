import XCTest
@testable import Fanito

private actor ScriptedSampler: SystemSampling {
    struct Request: Sendable {
        let forced: Bool
        let livePower: Bool
        let controlOnly: Bool
        let afterWake: Bool
        let recheckVolume: Bool
    }

    private(set) var requests: [Request] = []
    private(set) var live = false
    private var samples: [SystemSnapshot]
    private let gates: [Int: Gate]

    init(_ samples: [SystemSnapshot], gates: [Int: Gate] = [:]) {
        self.samples = samples
        self.gates = gates
    }

    func setPanelVisible(_ isVisible: Bool) { live = isVisible }

    func sample(
        forceSlowMetrics: Bool, livePower: Bool, controlOnly: Bool, afterWake: Bool, recheckVolume: Bool
    ) async -> SystemSnapshot {
        let index = requests.count
        requests.append(Request(forced: forceSlowMetrics, livePower: livePower, controlOnly: controlOnly,
                                afterWake: afterWake, recheckVolume: recheckVolume))
        if let gate = gates[index] { await gate.wait() }
        return samples[min(index, samples.count - 1)]
    }
}

@MainActor
final class SystemMonitorTests: XCTestCase {
    private let suite = "com.seaony.FanitoTests.monitor"
    private var defaults: UserDefaults!
    private var historyURL: URL!
    private var monitor: SystemMonitor!
    private var helper: FakeHelper!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        historyURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        helper = FakeHelper()
    }

    override func tearDown() async throws {
        monitor?.stop()
        monitor = nil
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: historyURL)
        FanThermalDemand.set(.init())
    }

    private func sample(_ seconds: Double, cpu: Double? = 45) -> SystemSnapshot {
        var sample = SystemSnapshot(date: Date(timeIntervalSince1970: 10000 + seconds))
        sample.power.cpuTemperatureCelsius = cpu
        sample.power.fans = [FanUsage(index: 0, name: "Test", revolutionsPerMinute: 2150,
                                      minimumRPM: 1200, maximumRPM: 5000, isManual: true)]
        sample.power.reportedFanCount = 1
        sample.network.downloadBytesPerSecond = 100 + seconds
        sample.diskActivity.writeBytesPerSecond = 200 + seconds
        return sample
    }

    private func start(_ sampler: ScriptedSampler, interval: TimeInterval = 5) {
        let alerts = AlertMonitor(defaults: defaults) { _ in XCTFail("未持续超限，不应发送通知") }
        monitor = SystemMonitor(samplingInterval: interval, sampler: sampler, defaults: defaults,
                                historyURL: historyURL, alertMonitor: alerts)
    }

    private func waitUntil(
        timeout: TimeInterval = 1, file: StaticString = #filePath, line: UInt = #line,
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !(await condition()) {
            guard ContinuousClock.now < deadline else {
                XCTFail("等待采样状态超时", file: file, line: line)
                throw CancellationError()
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    func testSlowDisplayStillControlsFansWithoutPublishingExtraHistory() async throws {
        let sampler = ScriptedSampler([sample(0, cpu: 35), sample(2, cpu: 90)])
        let controller = FanController(helper: helper, serviceManager: FakeServiceManager(), defaults: defaults)
        start(sampler)
        monitor.connect(controller)
        try await waitUntil { controller.serviceState == .ready && !controller.fans.isEmpty }
        controller.selectPreset(.builtIn(.strong))
        try await waitUntil(timeout: 4) { self.helper.writes.count >= 2 }
        let requests = await sampler.requests
        XCTAssertEqual(requests.map(\.controlOnly), [false, true])
        XCTAssertEqual(helper.writes.map { $0[0] }, [1580, 1770])
        XCTAssertEqual(monitor.feed.snapshot.power.cpuTemperatureCelsius, 35)
        XCTAssertEqual(controller.controlTemperature, 90)
        XCTAssertEqual(monitor.recentHistoryDates.count, 1)
    }

    func testForcedRefreshCoalescesAndRegularRefreshSurvivesControlOverlap() async throws {
        let first = Gate(), control = Gate()
        defer { first.open(); control.open() }
        let sampler = ScriptedSampler([sample(0), sample(5), sample(7), sample(10)], gates: [0: first, 2: control])
        start(sampler)
        try await waitUntil { await sampler.requests.count == 1 }
        monitor.refresh(forceSlowMetrics: true)
        monitor.refresh(forceSlowMetrics: true)
        first.open()
        try await waitUntil { self.monitor.downloadHistory == [100, 105] }
        monitor.refresh(controlOnly: true)
        try await waitUntil { await sampler.requests.count == 3 }
        monitor.refresh()
        control.open()
        try await waitUntil { self.monitor.downloadHistory == [100, 105, 110] }
        let requests = await sampler.requests
        XCTAssertEqual(requests.map(\.forced), [false, true, false, false])
        XCTAssertEqual(requests.map(\.controlOnly), [false, false, true, false])
    }

    func testWakeDiscardsInflightReadingAndRequestsFreshData() async throws {
        let stale = Gate()
        defer { stale.open() }
        let sampler = ScriptedSampler([sample(0, cpu: 99), sample(10, cpu: 40)], gates: [0: stale])
        let controller = FanController(helper: helper, serviceManager: FakeServiceManager(), defaults: defaults)
        start(sampler)
        monitor.connect(controller)
        try await waitUntil { await sampler.requests.count == 1 }
        controller.handlePowerEvent(.willSleep)
        controller.handlePowerEvent(.didWake(.dark))
        controller.handlePowerEvent(.didWake(.full))
        try await waitUntil { self.monitor.snapshot.power.cpuTemperatureCelsius == 40 }
        stale.open()
        monitor.refresh()
        try await waitUntil { self.monitor.recentHistoryDates.count == 2 }
        let requests = await sampler.requests
        XCTAssertEqual(requests.map(\.afterWake), [false, true, false])
        XCTAssertTrue(requests[1].forced)
        XCTAssertEqual(monitor.downloadHistory, [110, 110])
        XCTAssertEqual(monitor.thermalHistory.last?.peak, 40)
    }

    func testStaticSettingsStayIdleAndLiveSettingsForceRefresh() async throws {
        let sampler = ScriptedSampler([sample(0), sample(1), sample(2)])
        start(sampler)
        try await waitUntil { self.monitor.thermalRevision == 1 }
        monitor.setSamplingInterval(1)
        monitor.setSettingsNeedsLiveData(false)
        monitor.setSettingsOpen(true)
        XCTAssertFalse(monitor.showsLiveData)
        monitor.setSettingsNeedsLiveData(true)
        try await waitUntil { self.monitor.thermalRevision == 2 }
        let live = await sampler.live
        XCTAssertTrue(live)
        monitor.setPanelVisible(true)
        monitor.setSettingsOpen(false)
        XCTAssertTrue(monitor.showsLiveData)
        try await waitUntil { self.monitor.thermalRevision == 3 }
        monitor.setPanelVisible(false)
        try await waitUntil { await !sampler.live }
        XCTAssertFalse(monitor.showsLiveData)
        let requests = await sampler.requests
        XCTAssertEqual(requests.map(\.forced), [false, true, true])
    }

    func testAlertCrossingsRequestOnlyOutstandingRechecks() async throws {
        defaults.set(true, forKey: PreferenceKey.notificationAlerts)
        var high = sample(0, cpu: 95)
        high.volumes = [VolumeUsage(name: "Root", mountPath: "/", format: nil, totalBytes: 100, availableBytes: 1)]
        let sampler = ScriptedSampler([high, sample(2), sample(4)])
        start(sampler)
        try await waitUntil { self.monitor.thermalRevision == 1 }
        monitor.refresh()
        try await waitUntil { self.monitor.thermalRevision == 2 }
        monitor.refresh()
        try await waitUntil { self.monitor.thermalRevision == 3 }
        let requests = await sampler.requests
        XCTAssertEqual(requests.map(\.livePower), [false, true, false])
        XCTAssertEqual(requests.map(\.recheckVolume), [false, true, false])
    }

    func testThermalBucketPreservesPeakAndTrimsIndependentSeries() async throws {
        var first = sample(0, cpu: 80)
        first.power.gpuTemperatureCelsius = 70
        first.power.systemLoadWatts = 12
        first.gpu.utilizationPercent = 51
        var second = sample(4, cpu: 43)
        second.power.fans = []
        let sampler = ScriptedSampler([first, second, sample(61), sample(3605)])
        start(sampler)
        try await waitUntil { self.monitor.thermalRevision == 1 }
        monitor.refresh()
        try await waitUntil { self.monitor.thermalRevision == 2 }
        XCTAssertEqual(monitor.thermalHistory.count, 1)
        let bucket = try XCTUnwrap(monitor.thermalHistory.last)
        XCTAssertEqual(bucket.cpu, 43)
        XCTAssertEqual(bucket.gpu, 70)
        XCTAssertEqual(bucket.peak, 80)
        XCTAssertEqual(bucket.fanPercent, 25)
        XCTAssertEqual(bucket.fanRPM, [2150])
        monitor.refresh()
        try await waitUntil { self.monitor.thermalRevision == 3 }
        XCTAssertEqual(monitor.downloadHistory, [104, 161])
        XCTAssertEqual(monitor.diskWriteHistory, [204, 261])
        XCTAssertTrue(monitor.powerHistory.isEmpty)
        XCTAssertTrue(monitor.gpuHistory.isEmpty)
        monitor.refresh()
        try await waitUntil { self.monitor.thermalRevision == 4 }
        XCTAssertEqual(monitor.thermalHistory.map(\.date), [sample(61).date, sample(3605).date])
    }

    func testHistoryOnDiskContainsLastBucketAndRetainsPeakAcrossRestart() async throws {
        let startTime = floor(Date.now.timeIntervalSince1970 / 5) * 5
        var first = sample(0, cpu: 90)
        first.date = Date(timeIntervalSince1970: startTime)
        var second = sample(2, cpu: 55)
        second.date = first.date.addingTimeInterval(2)
        var later = sample(70, cpu: 42)
        later.date = first.date.addingTimeInterval(70)
        let sampler = ScriptedSampler([first, second, later])
        start(sampler)
        try await waitUntil { self.monitor.thermalRevision == 1 }
        monitor.refresh()
        try await waitUntil { self.monitor.thermalRevision == 2 }
        monitor.refresh()
        try await waitUntil { FileManager.default.fileExists(atPath: self.historyURL.path) }
        monitor.stop()
        start(sampler)
        XCTAssertEqual(monitor.thermalHistory.map(\.cpu), [55, 42])
        XCTAssertEqual(monitor.thermalHistory.map(\.peak), [90, 42])
    }

    func testNoSamplesAfterWakeStillHandsBackAtRenewedDeadline() async throws {
        let oldDeadline = Gate(), wakeDelay = Gate(), newDeadline = Gate(), extensionDelay = Gate()
        defer { oldDeadline.open(); wakeDelay.open(); newDeadline.open(); extensionDelay.open() }
        var now = 100.0
        var timeoutCount = 0
        var waitingForExtension = false
        let controller = FanController(helper: helper, serviceManager: FakeServiceManager(), defaults: defaults,
                                       clock: { now }, sleep: { delay in
            switch delay {
            case 2: await wakeDelay.wait()
            case 30:
                timeoutCount += 1
                await (timeoutCount == 1 ? oldDeadline : newDeadline).wait()
            case 20:
                waitingForExtension = true
                await extensionDelay.wait()
            default: XCTFail("意外的等待时长 \(delay)")
            }
        })
        try await waitUntil { controller.serviceState == .ready }
        controller.update(with: sample(0))
        controller.selectPreset(.builtIn(.balanced))
        try await waitUntil { timeoutCount == 1 && !controller.isApplying }
        controller.handlePowerEvent(.willSleep)
        controller.handlePowerEvent(.didWake(.full))
        controller.update(with: sample(1))
        now += 2
        wakeDelay.open()
        oldDeadline.open()
        try await waitUntil { self.helper.writes.count == 2 && timeoutCount == 2 && !controller.isApplying }
        now += 18
        controller.update(with: sample(20))
        now += 10
        newDeadline.open()
        try await waitUntil { waitingForExtension }
        XCTAssertEqual(helper.restores, 0)
        now += 20
        extensionDelay.open()
        try await waitUntil { self.helper.restores == 1 && !controller.isApplying }
        XCTAssertEqual(controller.activeMode, .automatic)
        XCTAssertNotNil(controller.lastError)
    }

    func testHistoryReloadDropsExpiredSamplesAndRecoversFromCorruptJSON() async throws {
        let now = Date()
        let saved = [SystemMonitor.ThermalSample(date: now.addingTimeInterval(-3700), cpu: 98, fanRPM: []),
                     SystemMonitor.ThermalSample(date: now.addingTimeInterval(-90), cpu: 42, fanRPM: [1600])]
        try JSONEncoder().encode(saved).write(to: historyURL)
        var next = sample(0)
        next.date = now
        let sampler = ScriptedSampler([next])
        start(sampler)
        XCTAssertEqual(monitor.thermalHistory.map(\.cpu), [42])
        monitor.stop()
        try Data("broken".utf8).write(to: historyURL)
        start(sampler)
        try await waitUntil { self.monitor.thermalHistory.count == 1 }
        XCTAssertEqual(monitor.thermalHistory.first?.cpu, 45)
    }
}
