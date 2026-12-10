import AppKit
import Combine
import Foundation
import os
import SwiftUI

/// 每次采样都通知一次：菜单栏和风扇控制要一直跟着走，面板关着也一样
@MainActor
final class SystemSampleFeed: ObservableObject {
    @Published fileprivate(set) var snapshot = SystemSnapshot()
}

@MainActor
final class SystemMonitor: ObservableObject {
    /// 最新一次采样。面板和设置都关着时照常更新，但不通知界面，关着的面板就不跟着每次采样重绘
    private(set) var snapshot = SystemSnapshot() {
        willSet { if showsLiveData { objectWillChange.send() } }
    }
    let feed = SystemSampleFeed()

    private let sampler = SystemSampler()
    private let alertMonitor = AlertMonitor()
    private var timer: AnyCancellable?
    private var refreshTask: Task<Void, Never>?
    private var samplingInterval: TimeInterval
    private var recentHistory: [HistorySample] = []
    /// 面板开着没有：采样快慢和面板里的动画都看它
    @Published private(set) var isPanelVisible = false
    /// 面板或设置开着：界面要跟着每次采样刷新
    @Published private(set) var showsLiveData = false
    private var isSettingsOpen = false
    private(set) var thermalHistory: [ThermalSample] = []
    /// 上次把温度历史写盘的时间：每分钟写一次，退出时再写一次
    private var thermalSavedAt = Date()
    private var terminateObserver: NSObjectProtocol?

    private static let log = Logger(subsystem: FanitoService.appBundleID, category: "system-monitor")

    /// 温度与风扇转速的历史点：每 5 秒一桶，保留 1 小时（最多约 720 个）
    struct ThermalSample: Codable {
        let date: Date
        var cpu: Double?
        var gpu: Double?
        var ssd: Double?
        var battery: Double?
        var fanRPM: [Double]
        /// 这一桶里各传感器出现过的最高读数；同一桶后来的读数会覆盖上面几项，最高温不能丢
        var peak: Double?
        /// 当时按每台风扇自己的最低、最高转速换算的百分比（0…100）再取平均，风扇柱用
        var fanPercent: Double?
    }

    nonisolated static let thermalBucketSeconds: TimeInterval = 5
    nonisolated static let thermalRetention: TimeInterval = 60 * 60

    private struct HistorySample {
        let date: Date
        let download: Double
        let upload: Double
        let gpu: Double?
        let diskRead: Double
        let diskWrite: Double
        /// 整机功耗，菜单栏「图表 + 数值」显示功耗时用
        let power: Double?
    }

    init(samplingInterval: TimeInterval = 0.5) {
        self.samplingInterval = samplingInterval
        // 重启后接着画上次的温度图，缺的那段图上断开
        thermalHistory = Self.loadThermalHistory()
        refresh()
        start()
        terminateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveThermalHistory() }
        }
    }

    func start() {
        timer?.cancel()
        timer = Timer.publish(every: activeInterval, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.refresh() }
    }

    /// 面板或设置开着时都按快节奏采样：面板的图表、设置里的「现在」读数和菜单栏预览都要实时
    private var isLive: Bool { isPanelVisible || isSettingsOpen }

    /// The menu bar label only needs a coarse tick; the fast interval is for the
    /// open panel's charts and the settings window.
    private var activeInterval: TimeInterval {
        isLive ? samplingInterval : max(samplingInterval, 2)
    }

    func setPanelVisible(_ isVisible: Bool) {
        guard isPanelVisible != isVisible else { return }
        Self.withoutAnimation {
            isPanelVisible = isVisible
            updateShowsLiveData()
        }
        applyLiveness(opening: isVisible)
    }

    func setSettingsOpen(_ isOpen: Bool) {
        guard isSettingsOpen != isOpen else { return }
        isSettingsOpen = isOpen
        Self.withoutAnimation { updateShowsLiveData() }
        applyLiveness(opening: isOpen)
    }

    private func applyLiveness(opening: Bool) {
        start()
        let live = isLive
        // The forced refresh has to land after the sampler knows the panel or settings
        // window is up, otherwise it still runs the idle intervals for that first pass.
        Task { [sampler] in
            await sampler.setPanelVisible(live)
            if opening {
                refresh(forceSlowMetrics: true)
            }
        }
    }

    private func updateShowsLiveData() {
        let shows = isPanelVisible || isSettingsOpen
        if showsLiveData != shows { showsLiveData = shows }
    }

    /// 打开面板或设置时界面直接换成关着期间攒下的最新数据，不播旧数字滚到新数字的动画
    static func withoutAnimation(_ body: () -> Void) {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }

    func stop() {
        timer?.cancel()
        timer = nil
        refreshTask?.cancel()
        refreshTask = nil
    }

    func setSamplingInterval(_ interval: TimeInterval) {
        guard samplingInterval != interval else { return }
        samplingInterval = interval
        start()
    }

    func refresh(forceSlowMetrics: Bool = false) {
        guard refreshTask == nil else { return }
        // 菜单栏显示功耗或温度时，面板关着也要每次采样都重读这两项
        let menuBarValue = UserDefaults.standard.string(forKey: PreferenceKey.menuBarValue).flatMap(MenuBarValue.init)
        let livePower = (menuBarValue ?? .fanSpeed) != .fanSpeed
        refreshTask = Task { [weak self, sampler] in
            let snapshot = await sampler.sample(forceSlowMetrics: forceSlowMetrics, livePower: livePower)
            guard !Task.isCancelled, let self else { return }
            apply(snapshot)
            refreshTask = nil
        }
    }

    var recentHistoryDates: [Date] { recentHistory.map(\.date) }
    var downloadHistory: [Double] { recentHistory.map(\.download) }
    var uploadHistory: [Double] { recentHistory.map(\.upload) }
    var gpuHistory: [Double] { recentHistory.compactMap(\.gpu) }
    var gpuHistoryDates: [Date] {
        recentHistory.compactMap { $0.gpu == nil ? nil : $0.date }
    }
    var diskReadHistory: [Double] { recentHistory.map(\.diskRead) }
    var diskWriteHistory: [Double] { recentHistory.map(\.diskWrite) }
    var powerHistory: [Double] { recentHistory.compactMap(\.power) }

    private func apply(_ snapshot: SystemSnapshot) {
        appendHistory(snapshot)
        self.snapshot = snapshot
        feed.snapshot = snapshot
        alertMonitor.evaluate(snapshot)
    }

    private func appendThermalHistory(_ snapshot: SystemSnapshot) {
        let power = snapshot.power
        let sample = ThermalSample(
            date: snapshot.date,
            cpu: power.cpuTemperatureCelsius,
            gpu: power.gpuTemperatureCelsius,
            ssd: snapshot.driveHealth.temperatureCelsius,
            battery: power.batteryTemperatureCelsius,
            fanRPM: power.fans.map(\.revolutionsPerMinute),
            peak: [power.cpuTemperatureCelsius, power.gpuTemperatureCelsius,
                   snapshot.driveHealth.temperatureCelsius, power.batteryTemperatureCelsius].compactMap { $0 }.max(),
            fanPercent: Self.fanPercent(power.fans)
        )
        let bucket = floor(snapshot.date.timeIntervalSince1970 / Self.thermalBucketSeconds)
        if let last = thermalHistory.last,
           floor(last.date.timeIntervalSince1970 / Self.thermalBucketSeconds) == bucket {
            // 同一桶内用最新值覆盖，缺失的字段保留旧值
            thermalHistory[thermalHistory.count - 1] = ThermalSample(
                date: sample.date,
                cpu: sample.cpu ?? last.cpu,
                gpu: sample.gpu ?? last.gpu,
                ssd: sample.ssd ?? last.ssd,
                battery: sample.battery ?? last.battery,
                fanRPM: sample.fanRPM.isEmpty ? last.fanRPM : sample.fanRPM,
                peak: [sample.peak, last.peak].compactMap { $0 }.max(),
                fanPercent: sample.fanPercent ?? last.fanPercent
            )
        } else {
            thermalHistory.append(sample)
            let cutoff = snapshot.date.addingTimeInterval(-Self.thermalRetention)
            if let firstKept = thermalHistory.firstIndex(where: { $0.date >= cutoff }), firstKept > 0 {
                thermalHistory.removeFirst(firstKept)
            }
            if snapshot.date.timeIntervalSince(thermalSavedAt) >= 60 { saveThermalHistory() }
        }
    }

    /// 每台风扇用自己的范围换算，和风扇卡片的绿条同一算法；读不到范围的风扇不算
    private static func fanPercent(_ fans: [FanUsage]) -> Double? {
        let percents = fans.compactMap { fan -> Double? in
            guard let low = fan.minimumRPM, let high = fan.maximumRPM else { return nil }
            return FanRPMScale.percent(forRPM: fan.revolutionsPerMinute, minimumRPM: low, maximumRPM: high)
        }
        return percents.isEmpty ? nil : percents.reduce(0, +) / Double(percents.count)
    }

    // MARK: 温度历史存盘

    /// Application Support/com.seaony.Fanito/thermal-history.json
    private static var thermalHistoryURL: URL? {
        try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(FanitoService.appBundleID, isDirectory: true)
            .appendingPathComponent("thermal-history.json")
    }

    /// 读回上次存的历史，只留最近 1 小时；第一次启动没有文件
    private static func loadThermalHistory() -> [ThermalSample] {
        guard let url = thermalHistoryURL, let data = try? Data(contentsOf: url) else { return [] }
        do {
            let cutoff = Date().addingTimeInterval(-thermalRetention)
            return try JSONDecoder().decode([ThermalSample].self, from: data).filter { $0.date >= cutoff }
        } catch {
            log.error("Thermal history unreadable: \(error.localizedDescription, privacy: .public)")
            return []
        }
    }

    private func saveThermalHistory() {
        thermalSavedAt = Date()
        guard let url = Self.thermalHistoryURL else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(thermalHistory).write(to: url, options: .atomic)
        } catch {
            Self.log.error("Thermal history not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func appendHistory(_ snapshot: SystemSnapshot) {
        appendThermalHistory(snapshot)
        let sample = HistorySample(
            date: snapshot.date,
            download: snapshot.network.downloadBytesPerSecond,
            upload: snapshot.network.uploadBytesPerSecond,
            gpu: snapshot.gpu.utilizationPercent,
            diskRead: snapshot.diskActivity.readBytesPerSecond,
            diskWrite: snapshot.diskActivity.writeBytesPerSecond,
            power: snapshot.power.systemLoadWatts
        )
        recentHistory.append(sample)
        let recentCutoff = snapshot.date.addingTimeInterval(-60)
        recentHistory.removeAll { $0.date < recentCutoff }
    }
}
