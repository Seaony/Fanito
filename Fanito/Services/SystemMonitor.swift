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

/// 仅在面板开关时通知，供无需跟随每次采样刷新的控件（如底栏运行时间）订阅
@MainActor
final class PanelVisibilityState: ObservableObject {
    @Published fileprivate(set) var isPanelVisible = false
}

@MainActor
final class SystemMonitor: ObservableObject {
    /// 最新一次采样。面板和设置都关着时照常更新，但不通知界面，关着的面板就不跟着每次采样重绘
    private(set) var snapshot = SystemSnapshot() {
        willSet { if showsLiveData { objectWillChange.send() } }
    }
    let feed = SystemSampleFeed()
    let visibility = PanelVisibilityState()

    private let sampler = SystemSampler()
    private let alertMonitor = AlertMonitor()
    private var timer: AnyCancellable?
    private var refreshTask: Task<Void, Never>?
    private var samplingInterval: TimeInterval
    /// 面板开着没有：采样快慢和面板里的动画都看它
    @Published private(set) var isPanelVisible = false
    /// 面板或设置开着：界面要跟着每次采样刷新
    @Published private(set) var showsLiveData = false
    private var isSettingsOpen = false

    private(set) var thermalHistory: [ThermalSample] = []
    /// 每次 thermalHistory 变更递增，图表据此跳过无意义的重算与分桶
    private(set) var thermalRevision: UInt64 = 0
    private var lastSavedThermalRevision: UInt64 = 0
    /// 上次把温度历史写盘的时间：每分钟写一次，退出时再写一次
    private var thermalSavedAt = Date()
    private var pendingForcedRefresh = false
    private var observers: [NSObjectProtocol] = []
    private var cachedLivePower = false

    /// 串行落盘队列：定时异步写与退出同步写共用同一队列，避免旧快照反覆盖新数据
    private nonisolated static let persistenceQueue = DispatchQueue(
        label: "\(FanitoService.appBundleID).thermal-history",
        qos: .utility
    )

    // 直接维护平铺历史数组，避免视图每次刷新时 7 次全量 .map/.compactMap 分配新数组
    private(set) var recentHistoryDates: [Date] = []
    private(set) var downloadHistory: [Double] = []
    private(set) var uploadHistory: [Double] = []
    private(set) var diskReadHistory: [Double] = []
    private(set) var diskWriteHistory: [Double] = []
    private(set) var gpuHistory: [Double] = []
    private(set) var gpuHistoryDates: [Date] = []
    private(set) var powerHistory: [Double] = []
    private var powerHistoryDates: [Date] = []

    private nonisolated static let log = Logger(subsystem: FanitoService.appBundleID, category: "system-monitor")

    /// 温度与风扇转速的历史点：每 5 秒一桶，保留 1 小时（最多约 720 个）
    struct ThermalSample: Codable, Sendable {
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

    init(samplingInterval: TimeInterval = 0.5) {
        self.samplingInterval = samplingInterval
        reloadMenuBarPreference()
        // 重启后接着画上次的温度图，缺的那段图上断开
        thermalHistory = Self.loadThermalHistory()
        if !thermalHistory.isEmpty { thermalRevision &+= 1 }
        lastSavedThermalRevision = thermalRevision
        refresh()
        start()
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveThermalHistory(synchronous: true) }
        })
        observers.append(center.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadMenuBarPreference() }
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func reloadMenuBarPreference() {
        let menuBarValue = UserDefaults.standard.string(forKey: PreferenceKey.menuBarValue).flatMap(MenuBarValue.init)
        cachedLivePower = (menuBarValue ?? .fanSpeed) != .fanSpeed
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
            visibility.isPanelVisible = isVisible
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
        if refreshTask != nil {
            // 打开面板触发的强制刷新撞上在途采样时记下标记，当前采样结束后立刻补刷一次
            if forceSlowMetrics { pendingForcedRefresh = true }
            return
        }
        let livePower = cachedLivePower
        refreshTask = Task { [weak self, sampler] in
            let snapshot = await sampler.sample(forceSlowMetrics: forceSlowMetrics, livePower: livePower)
            guard !Task.isCancelled, let self else { return }
            apply(snapshot)
            refreshTask = nil
            if pendingForcedRefresh {
                pendingForcedRefresh = false
                refresh(forceSlowMetrics: true)
            }
        }
    }

    private func apply(_ snapshot: SystemSnapshot) {
        appendHistory(snapshot)
        self.snapshot = snapshot
        feed.snapshot = snapshot
        alertMonitor.evaluate(snapshot)
    }

    private func appendThermalHistory(_ snapshot: SystemSnapshot) {
        let power = snapshot.power
        let cpu = power.cpuTemperatureCelsius
        let gpu = power.gpuTemperatureCelsius
        let ssd = snapshot.driveHealth.temperatureCelsius
        let battery = power.batteryTemperatureCelsius

        var peak: Double? = cpu
        if let gpu { peak = peak.map { max($0, gpu) } ?? gpu }
        if let ssd { peak = peak.map { max($0, ssd) } ?? ssd }
        if let battery { peak = peak.map { max($0, battery) } ?? battery }

        let sample = ThermalSample(
            date: snapshot.date,
            cpu: cpu,
            gpu: gpu,
            ssd: ssd,
            battery: battery,
            fanRPM: power.fans.map(\.revolutionsPerMinute),
            peak: peak,
            fanPercent: Self.fanPercent(power.fans)
        )
        let bucket = floor(snapshot.date.timeIntervalSince1970 / Self.thermalBucketSeconds)
        if let last = thermalHistory.last,
           floor(last.date.timeIntervalSince1970 / Self.thermalBucketSeconds) == bucket {
            // 同一桶内用最新值覆盖，缺失的字段保留旧值
            let mergedPeak: Double? = if let a = sample.peak, let b = last.peak {
                max(a, b)
            } else {
                sample.peak ?? last.peak
            }
            thermalHistory[thermalHistory.count - 1] = ThermalSample(
                date: sample.date,
                cpu: sample.cpu ?? last.cpu,
                gpu: sample.gpu ?? last.gpu,
                ssd: sample.ssd ?? last.ssd,
                battery: sample.battery ?? last.battery,
                fanRPM: sample.fanRPM.isEmpty ? last.fanRPM : sample.fanRPM,
                peak: mergedPeak,
                fanPercent: sample.fanPercent ?? last.fanPercent
            )
        } else {
            thermalHistory.append(sample)
            let cutoff = snapshot.date.addingTimeInterval(-Self.thermalRetention)
            if let firstKept = thermalHistory.firstIndex(where: { $0.date >= cutoff }) {
                if firstKept > 0 { thermalHistory.removeFirst(firstKept) }
            } else {
                thermalHistory.removeAll()
            }
            if snapshot.date.timeIntervalSince(thermalSavedAt) >= 60 {
                saveThermalHistory(synchronous: false)
            }
        }
        thermalRevision &+= 1
    }

    /// 每台风扇用自己的范围换算，和风扇卡片的绿条同一算法；读不到范围的风扇不算
    private static func fanPercent(_ fans: [FanUsage]) -> Double? {
        var sum = 0.0
        var count = 0
        for fan in fans {
            guard let low = fan.minimumRPM, let high = fan.maximumRPM else { continue }
            sum += FanRPMScale.percent(forRPM: fan.revolutionsPerMinute, minimumRPM: low, maximumRPM: high)
            count += 1
        }
        return count > 0 ? sum / Double(count) : nil
    }

    // MARK: 温度历史存盘

    /// Application Support/com.seaony.Fanito/thermal-history.json
    private nonisolated static let thermalHistoryURL: URL? = {
        try? FileManager.default
            .url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent(FanitoService.appBundleID, isDirectory: true)
            .appendingPathComponent("thermal-history.json")
    }()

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

    private func saveThermalHistory(synchronous: Bool) {
        guard thermalRevision != lastSavedThermalRevision else { return }
        thermalSavedAt = Date()
        lastSavedThermalRevision = thermalRevision
        guard let url = Self.thermalHistoryURL else { return }
        let snapshot = thermalHistory
        if synchronous {
            Self.persistenceQueue.sync {
                Self.writeThermalHistory(snapshot, to: url)
            }
        } else {
            Self.persistenceQueue.async {
                Self.writeThermalHistory(snapshot, to: url)
            }
        }
    }

    private nonisolated static func writeThermalHistory(_ history: [ThermalSample], to url: URL) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(history).write(to: url, options: .atomic)
        } catch {
            log.error("Thermal history not saved: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func appendHistory(_ snapshot: SystemSnapshot) {
        appendThermalHistory(snapshot)
        let date = snapshot.date
        recentHistoryDates.append(date)
        downloadHistory.append(snapshot.network.downloadBytesPerSecond)
        uploadHistory.append(snapshot.network.uploadBytesPerSecond)
        diskReadHistory.append(snapshot.diskActivity.readBytesPerSecond)
        diskWriteHistory.append(snapshot.diskActivity.writeBytesPerSecond)
        if let gpu = snapshot.gpu.utilizationPercent {
            gpuHistory.append(gpu)
            gpuHistoryDates.append(date)
        }
        if let power = snapshot.power.systemLoadWatts {
            powerHistory.append(power)
            powerHistoryDates.append(date)
        }

        let recentCutoff = date.addingTimeInterval(-60)
        if let firstKept = recentHistoryDates.firstIndex(where: { $0 >= recentCutoff }) {
            if firstKept > 0 {
                recentHistoryDates.removeFirst(firstKept)
                downloadHistory.removeFirst(firstKept)
                uploadHistory.removeFirst(firstKept)
                diskReadHistory.removeFirst(firstKept)
                diskWriteHistory.removeFirst(firstKept)
            }
        } else {
            recentHistoryDates.removeAll()
            downloadHistory.removeAll()
            uploadHistory.removeAll()
            diskReadHistory.removeAll()
            diskWriteHistory.removeAll()
        }
        if let firstGPU = gpuHistoryDates.firstIndex(where: { $0 >= recentCutoff }) {
            if firstGPU > 0 {
                gpuHistoryDates.removeFirst(firstGPU)
                gpuHistory.removeFirst(firstGPU)
            }
        } else if !gpuHistoryDates.isEmpty {
            gpuHistoryDates.removeAll()
            gpuHistory.removeAll()
        }
        if let firstPower = powerHistoryDates.firstIndex(where: { $0 >= recentCutoff }) {
            if firstPower > 0 {
                powerHistoryDates.removeFirst(firstPower)
                powerHistory.removeFirst(firstPower)
            }
        } else if !powerHistoryDates.isEmpty {
            powerHistoryDates.removeAll()
            powerHistory.removeAll()
        }
    }
}
