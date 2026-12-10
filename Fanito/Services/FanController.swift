import AppKit
import Combine
import Foundation
import os
import SwiftUI

/// 风扇控制的唯一入口：模式、预设、手动转速和「交还 macOS」。
/// 界面只读取这里的 `@Published` 状态并调用方法；真正写硬件的地方集中在 `apply()`。
@MainActor
final class FanController: ObservableObject {
    // MARK: - 类型

    /// 后台服务（写风扇需要的特权助手）的状态。
    enum ServiceState: Equatable {
        /// 正在检查。
        case checking
        /// 还没安装。
        case notInstalled
        /// 已注册，等用户在「登录项」里批准。
        case requiresApproval
        /// 可用。
        case ready
        /// 不可用，附原因（含错误码）。
        case unavailable(String)
    }

    /// 当前的控制模式。
    enum Mode: Equatable {
        /// 交给 macOS 自己调节。
        case automatic
        /// 按某个预设的温度曲线调速。
        case preset(CoolingPresetID)
        /// 手动固定转速。
        case manual
    }

    // MARK: - 服务

    /// 后台服务状态。
    @Published private(set) var serviceState: ServiceState = .checking

    /// 安装并注册后台服务。需要用户在系统设置的「登录项」里批准时会自动打开该页。
    /// 服务已注册但连不上（`.unavailable`）时，先注销再重新注册，换一个新的服务进程。
    func installService() {
        var isUnavailable = false
        if case .unavailable = serviceState { isUnavailable = true }
        serviceState = .checking
        if isUnavailable, serviceManager.refresh() == .enabled {
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await serviceManager.reRegister()
                } catch {
                    lastError = Self.describe(error, FanitoLocalization.string("Couldn't install the fan control service:"))
                }
                if serviceManager.refresh() == .requiresApproval { serviceManager.openSettings() }
                refreshServiceStatus()
            }
            return
        }
        do {
            try serviceManager.register()
            serviceManager.markCurrentBundleRegistered()
        } catch {
            let registration = serviceManager.refresh()
            // 已经注册过会抛错，但状态是好的，不算失败
            if registration != .enabled && registration != .requiresApproval {
                lastError = Self.describe(error, FanitoLocalization.string("Couldn't install the fan control service:"))
            }
        }
        if serviceManager.refresh() == .requiresApproval { serviceManager.openSettings() }
        refreshServiceStatus()
    }

    /// 卸载后台服务。风扇还在手动时先交还 macOS。
    /// 在控制中必须先确认交还成功才注销；交还失败或超时就保留服务，并说明没卸载。
    func uninstallService() {
        pendingRequest = nil
        cancelLockoutRetry()
        Task { [weak self] in
            guard let self else { return }
            if mode != .automatic { setMode(.automatic) } else if controlEngaged { apply() }
            await waitForWriteToFinish(timeout: Self.uninstallHandBackTimeout)
            if isControlling || controlEngaged || writeInFlight {
                let reason = lastError ?? FanitoLocalization.string("no reply in time")
                lastError = FanitoLocalization.format(
                    "The service was not removed because the fans couldn't be handed back to macOS: %@", reason
                )
                return
            }
            do {
                try await serviceManager.unregister()
            } catch {
                // 本来就没注册时注销会报错，但结果就是想要的
                if serviceManager.refresh() != .notRegistered {
                    lastError = Self.describe(error, FanitoLocalization.string("Couldn't remove the fan control service:"))
                }
            }
            refreshServiceStatus()
        }
    }

    /// 打开系统设置里的「登录项」页，供用户批准服务。
    func openLoginItemsSettings() {
        serviceManager.openSettings()
    }

    /// 重新检查服务状态：先读系统里的注册状态，已启用再确认服务进程真的能连上。
    /// 在启动、面板打开、从系统设置回到 Fanito 时调用。
    func refreshServiceStatus() {
        lastServiceRefresh = ProcessInfo.processInfo.systemUptime
        switch serviceManager.refresh() {
        case .enabled:
            // 已经确认可用就不再每次都去连服务
            if serviceState != .ready { verifyService() }
        case .requiresApproval:
            serviceState = .requiresApproval
        case .notRegistered:
            serviceState = .notInstalled
        case .unavailable:
            serviceState = .unavailable(FanitoLocalization.string("The system reported an unknown service status."))
        }
    }

    // MARK: - 模式

    /// 当前模式。
    @Published private(set) var mode: Mode
    /// 硬件已确认由 Fanito 接管风扇：写入成功后为 true，确认交还 macOS 成功后才为 false。
    /// 交还进行中保持 true（同时 `isApplying` 为 true）；交还失败保持 true，原因在 `lastError`。
    /// 与 `mode`（用户请求的模式）分开：请求了不等于硬件已经执行。
    @Published private(set) var isControlling = false
    /// 硬件确认生效的模式：写入确认成功后才更新，写入失败回滚或确认交还后撤回成 `.automatic`。
    /// `mode` 是用户请求的模式，界面「运行中」和模式名应看这个。
    @Published private(set) var activeMode: Mode = .automatic
    /// 正在把模式写给硬件。
    @Published private(set) var isApplying = false
    /// 最近一次失败的原因，带具体原因和错误码；成功后为 nil。
    @Published private(set) var lastError: String?

    /// 交还 macOS。
    func selectAutomatic() { setMode(.automatic) }

    /// 切到某个预设；预设不存在时忽略。
    func selectPreset(_ id: CoolingPresetID) {
        guard preset(for: id) != nil else { return }
        setMode(.preset(id))
    }

    /// 切到手动模式，使用当前保存的手动转速。
    func selectManual() { setMode(.manual) }

    /// 清掉错误提示。
    func clearError() { lastError = nil }

    // MARK: - 手动转速

    /// 手动百分比 0…100：0% 是风扇最低转速，100% 是最高转速。同步时所有风扇用它。
    @Published private(set) var manualPercent: Double
    /// 「两个风扇一起调」。
    @Published private(set) var syncManualFans: Bool
    /// 不同步时每个风扇各自的百分比，键是 `FanUsage.index`。
    @Published private(set) var manualFanPercents: [Int: Double]

    /// 设置统一的手动百分比；同步关闭时也会把所有风扇一并设成这个值。
    func setManualPercent(_ percent: Double) {
        manualPercent = Self.clampedPercent(percent)
        if !syncManualFans {
            for index in fans.map(\.index) { manualFanPercents[index] = manualPercent }
        }
        persistManual()
        if mode == .manual { apply() }
    }

    /// 设置某个风扇的手动百分比（仅同步关闭时有意义）。
    func setManualPercent(_ percent: Double, forFan index: Int) {
        manualFanPercents[index] = Self.clampedPercent(percent)
        persistManual()
        if mode == .manual { apply() }
    }

    /// 开关「两个风扇一起调」。关闭时各风扇从当前统一值开始；打开时统一值取第一个风扇的值。
    func setSyncManualFans(_ isSynced: Bool) {
        guard isSynced != syncManualFans else { return }
        if isSynced {
            if let first = fans.first { manualPercent = manualPercent(forFan: first.index) }
        } else {
            // 两个风扇都从当前统一值开始，不恢复之前各自的旧值
            for fan in fans { manualFanPercents[fan.index] = manualPercent }
        }
        syncManualFans = isSynced
        persistManual()
        if mode == .manual { apply() }
    }

    /// 某个风扇实际使用的手动百分比：同步时是统一值，否则是它自己的值。
    func manualPercent(forFan index: Int) -> Double {
        syncManualFans ? manualPercent : (manualFanPercents[index] ?? manualPercent)
    }

    // MARK: - 交还 macOS

    /// 手动模式保持多久后自动交还 macOS；预设按温度曲线调速，不计时。
    @Published var automaticRestoreDuration: AutomaticRestoreDuration {
        didSet {
            UserDefaults.standard.set(automaticRestoreDuration.rawValue, forKey: FanPreferenceKey.automaticRestoreDuration)
            if mode == .manual { scheduleHandBack() }
        }
    }
    /// 到这个时间自动交还 macOS；只在手动模式有值，其余模式或「不自动交还」时为 nil。
    @Published private(set) var handBackDeadline: Date?
    /// 启动 Fanito 时的行为。
    @Published var launchBehavior: FanLaunchBehavior {
        didSet { UserDefaults.standard.set(launchBehavior.rawValue, forKey: FanPreferenceKey.launchBehavior) }
    }

    /// 退出前同步交还 macOS：App 终止时自动调用（见 `init` 里的终止通知），也可以手动调。
    /// 最多等 `quitHandBackTimeout` 秒；等不到回复时 App 退出会断开连接，服务在最后一个客户端断开时自己交还。
    /// 不清除上次模式，下次启动按「启动行为」恢复。
    func handBackForQuit() {
        handBackTask?.cancel()
        cancelReapply()
        lockoutTask?.cancel()
        restoreRetryTask?.cancel()
        // 本次运行没接管过风扇就不用连服务，也不会为了退出去创建连接
        guard controlEngaged || mode != .automatic else { return }
        guard serviceManager.refresh() == .enabled else { return }
        if helper.restoreAutomaticBlocking(timeout: Self.quitHandBackTimeout) {
            controlEngaged = false
        } else {
            Self.log.error("Hand-back at quit was not confirmed in time")
        }
    }

    /// 卸载服务前等待交还确认的最长时间（秒）。
    static let uninstallHandBackTimeout: TimeInterval = 15

    /// 退出时等待交还确认的最长时间（秒）。
    static let quitHandBackTimeout: TimeInterval = 4

    // MARK: - 预设

    /// 全部预设：内置在前，自定义在后。
    var presets: [FanPreset] {
        BuiltInCoolingPreset.allCases.map { preset(for: .builtIn($0))! }
            + customPresets.map { preset(for: .custom($0.id))! }
    }

    /// 放在面板里的预设，最多 3 个，按面板顺序。
    var pinnedPresets: [FanPreset] {
        pinnedIDs.compactMap { preset(for: $0) }
    }

    /// 面板最多放几个预设。
    static let maximumPinnedCount = 3

    /// 把预设放进 / 移出面板。放进时已满 3 个返回 false。
    @discardableResult
    func setPinned(_ id: CoolingPresetID, _ isPinned: Bool) -> Bool {
        guard preset(for: id) != nil else { return false }
        if isPinned {
            if pinnedIDs.contains(id) { return true }
            guard pinnedIDs.count < Self.maximumPinnedCount else { return false }
            pinnedIDs.append(id)
        } else {
            pinnedIDs.removeAll { $0 == id }
        }
        persistPinned()
        return true
    }

    /// 调整面板里的顺序，把预设移到第 `index` 位（从 0 起）。
    func movePinned(_ id: CoolingPresetID, to index: Int) {
        guard let from = pinnedIDs.firstIndex(of: id) else { return }
        pinnedIDs.remove(at: from)
        pinnedIDs.insert(id, at: min(max(index, 0), pinnedIDs.count))
        persistPinned()
    }

    /// 新建一个自定义预设（默认名「自定义 N」，均衡曲线），不自动切换也不放进面板。已达 6 个返回 nil。
    func createPreset() -> CoolingPresetID? {
        guard customPresets.count < CustomPresetRules.maximumCount else { return nil }
        let name = CustomPresetRules.defaultName(takenNames: presets.map(\.title))
        let created = CustomCoolingPreset(
            name: name,
            symbol: CustomPresetSymbol.defaultSymbol,
            curve: BuiltInCoolingPreset.balanced.factoryCurve
        )
        customPresets.append(created)
        CustomCoolingPresetStore.save(customPresets)
        return .custom(created.id)
    }

    /// 删除自定义预设；内置预设不能删。正在运行时先交还 macOS。
    func deletePreset(_ id: CoolingPresetID) {
        guard case .custom(let uuid) = id, customPresets.contains(where: { $0.id == uuid }) else { return }
        if mode == .preset(id) { selectAutomatic() }
        // 针对这个预设的后台重试作废，免得删掉后又被它接管
        if lockoutResumable == .preset(id) { cancelLockoutRetry() }
        customPresets.removeAll { $0.id == uuid }
        pinnedIDs.removeAll { $0 == id }
        CustomCoolingPresetStore.save(customPresets)
        persistPinned()
    }

    /// 重命名自定义预设。成功返回 nil，否则返回名字的问题（`message` 可直接显示）。
    @discardableResult
    func renamePreset(_ id: CoolingPresetID, to name: String) -> CustomPresetRules.NameProblem? {
        guard case .custom(let uuid) = id,
              let index = customPresets.firstIndex(where: { $0.id == uuid }) else { return .empty }
        let taken = presets.filter { $0.id != id }.map(\.title)
        if let problem = CustomPresetRules.problem(with: name, takenNames: taken) { return problem }
        customPresets[index].name = CustomPresetRules.normalized(name)
        CustomCoolingPresetStore.save(customPresets)
        return nil
    }

    /// 某个预设当前的曲线；预设不存在时返回均衡出厂曲线。
    func curve(for id: CoolingPresetID) -> FanCurveProfile {
        switch id {
        case .builtIn(let preset):
            builtInCurves[preset] ?? preset.factoryCurve
        case .custom(let uuid):
            customPresets.first { $0.id == uuid }?.curve ?? BuiltInCoolingPreset.balanced.factoryCurve
        }
    }

    /// 保存曲线（自动整理合法）。正在运行的预设会立即重新下发。
    func updateCurve(_ curve: FanCurveProfile, for id: CoolingPresetID) {
        let cleaned = curve.sanitized()
        switch id {
        case .builtIn(let preset):
            builtInCurves[preset] = cleaned
            persistBuiltInCurves()
        case .custom(let uuid):
            guard let index = customPresets.firstIndex(where: { $0.id == uuid }) else { return }
            customPresets[index].curve = cleaned
            CustomCoolingPresetStore.save(customPresets)
        }
        recomputeTargets()
        if mode == .preset(id) { apply() }
    }

    /// 恢复出厂曲线；自定义预设恢复成新建时的均衡曲线。
    func resetToFactory(_ id: CoolingPresetID) {
        let factory = id.builtInPreset?.factoryCurve ?? BuiltInCoolingPreset.balanced.factoryCurve
        updateCurve(factory, for: id)
    }

    /// 曲线是否已经是出厂形状。
    func hasFactoryCurve(_ id: CoolingPresetID) -> Bool {
        let factory = id.builtInPreset?.factoryCurve ?? BuiltInCoolingPreset.balanced.factoryCurve
        return curve(for: id).hasSameShape(as: factory)
    }

    // MARK: - 当前调节状态

    // 下面五项每次采样都变：面板和设置都关着时照常更新、但不通知界面，关着的面板就不跟着重绘

    /// 最近一次采样里检测到的风扇（含最低 / 最高 / 目标转速、是否手动）。
    private(set) var fans: [FanUsage] = [] { willSet { liveDataWillChange() } }
    /// 最近一次的温度读数。
    private(set) var temperatureReading: FanTemperatureReading? { willSet { liveDataWillChange() } }
    /// 正在运行的预设按其温度来源算出的温度；不在预设模式或读不到时为 nil。
    private(set) var controlTemperature: Double? { willSet { liveDataWillChange() } }
    /// 正在运行的预设曲线在当前温度下的百分比（0…100）；不在预设模式时为 nil。
    private(set) var curveOutputPercent: Double? { willSet { liveDataWillChange() } }
    /// 每个风扇的目标转速，顺序与 `fans` 一致；风扇读不到最低 / 最高转速时该项为 nil。
    /// 自动模式下为空数组。
    private(set) var targetRPMs: [Double?] = [] { willSet { liveDataWillChange() } }

    private var showsLiveData = false

    /// 面板或设置打开、关上时由 App 调用；打开时把关着期间的最新值一次给界面，不播动画
    func setShowsLiveData(_ shows: Bool) {
        guard showsLiveData != shows else { return }
        showsLiveData = shows
        if shows { SystemMonitor.withoutAnimation { objectWillChange.send() } }
    }

    private func liveDataWillChange() {
        if showsLiveData { objectWillChange.send() }
    }

    /// 任意预设当前温度下的输出百分比，供曲线编辑器标「现在」点；读不到温度时为 nil。
    func outputPercent(for id: CoolingPresetID) -> (celsius: Double, percent: Double)? {
        let profile = curve(for: id)
        guard let reading = temperatureReading,
              let celsius = profile.sensor.temperature(in: reading) else { return nil }
        return (celsius, profile.percent(at: celsius))
    }

    /// 由 App 每次采样后调用：更新风扇和温度，重新计算目标转速，预设模式下重新下发。
    func update(with snapshot: SystemSnapshot) {
        fans = snapshot.power.fans
        temperatureReading = FanTemperatureReading(snapshot: snapshot)
        helper.setExpectedFanCount(fans.count)
        pollServiceStatus()
        if needsInitialApply { restoreLastModeAtLaunch() }
        // 启动恢复、唤醒、连接重置后的重新下发在进行时，曲线评估让路，免得抢在它前面写
        if case .preset(let id) = mode, !isPausedForSleep, !needsInitialApply, !isReapplying {
            stepCurve(for: id)
        } else {
            recomputeTargets()
        }
    }

    // MARK: - 换算

    /// 百分比换成转速：0% = 最低转速，100% = 最高转速。
    static func rpm(forPercent percent: Double, minimumRPM: Double, maximumRPM: Double) -> Double {
        FanRPMScale.rpm(forPercent: percent, minimumRPM: minimumRPM, maximumRPM: maximumRPM)
    }

    /// 转速换成百分比。
    static func percent(forRPM rpm: Double, minimumRPM: Double, maximumRPM: Double) -> Double {
        FanRPMScale.percent(forRPM: rpm, minimumRPM: minimumRPM, maximumRPM: maximumRPM)
    }

    // MARK: - 内部状态

    private var builtInCurves: [BuiltInCoolingPreset: FanCurveProfile]
    @Published private(set) var customPresets: [CustomCoolingPreset]
    private var pinnedIDs: [CoolingPresetID]
    private var handBackTask: Task<Void, Never>?

    // 后端运行状态
    private let helper: FanHelperControlling
    private let serviceManager: FanServiceControlling
    private var powerObserver: SystemPowerObserver?
    private var observers: [NSObjectProtocol] = []
    private var isPausedForSleep = false
    private var handBackRemainingAtSleep: TimeInterval?
    private var writeInFlight = false
    private var pendingApply: (policy: WritePolicy, force: Bool)?
    /// 上次成功写入的每个风扇的目标转速（取整），用来跳过重复写入。
    private var lastSentTargets: [Int: Int]?
    /// 本次运行里是否接管过风扇、还没确认交还。
    private var controlEngaged = false
    /// 预设模式经滞后和步长限制后的实际输出百分比。
    private var appliedPercent: Double?
    private var lastCurveStepUptime: TimeInterval = 0
    private var missingTemperatureSteps = 0
    private var consecutiveWriteFailures = 0
    private var reapplyTask: Task<Void, Never>?
    private var restoreRetryTask: Task<Void, Never>?
    private var restoreRetryCount = 0
    private var needsInitialApply = false
    private var lastServiceRefresh: TimeInterval = 0
    private var isVerifyingService = false
    private var serviceMigrationAttempted = false
    private var lockoutTask: Task<Void, Never>?
    private var lockoutResumable: Mode?
    private var lockoutStartedUptime: TimeInterval = 0
    private var lockoutAttempts = 0
    private var inLockoutAttempt = false
    private var lastWriteWasLockout = false
    /// 每次用户请求（切换模式、放弃接管）加一；写入的回复带着发起时的代际，旧回复不能改写新状态。
    /// 重新下发正在进行：期间曲线周期评估让路，首个曲线写入和恢复共用同一道门槛。
    private var isReapplying = false
    private var reapplyEpoch = 0
    /// 用户请求了模式但服务还没就绪（未安装、等批准）：服务变 ready 后自动完成。
    private var pendingRequest: Mode?
    /// 启动恢复等依赖（服务、风扇读数、温度）的截止时间。
    private var launchRestoreDeadline: TimeInterval = 0
    private var lockoutReason: String?
    private var lockoutNextDelay: TimeInterval = 0
    private var requestGeneration = 0
    /// 每次睡眠加一；睡眠前发出的写入，回复在睡眠后到达时作废。
    private var sleepEpoch = 0
    /// 硬件确认过的预设输出百分比；曲线的滞后、步长和「是否重写」都以它为准，失败后清空。
    private var confirmedPercent: Double?
    /// 放弃接管的原因；要等确认交还后才对用户说「已交还」。
    private var pendingHandBackReason: String?

    /// 参数只给测试用：传入假的服务客户端和注册管理，不连真实系统服务。
    init(helper: FanHelperControlling? = nil, serviceManager: FanServiceControlling? = nil) {
        self.helper = helper ?? FanHelperClient()
        self.serviceManager = serviceManager ?? FanServiceManager()
        let defaults = UserDefaults.standard

        var curves: [BuiltInCoolingPreset: FanCurveProfile] = [:]
        if let data = defaults.data(forKey: FanPreferenceKey.builtInCurves),
           let decoded = try? JSONDecoder().decode([String: FanCurveProfile].self, from: data) {
            for (raw, profile) in decoded {
                if let preset = BuiltInCoolingPreset(rawValue: raw) { curves[preset] = profile.sanitized() }
            }
        }
        builtInCurves = curves

        let custom = CustomCoolingPresetStore.load(defaults: defaults)
        customPresets = custom

        let validIDs = Set(
            BuiltInCoolingPreset.allCases.map { CoolingPresetID.builtIn($0) } + custom.map { .custom($0.id) }
        )
        if let tokens = defaults.stringArray(forKey: FanPreferenceKey.pinnedPresets) {
            var seen = Set<CoolingPresetID>()
            pinnedIDs = tokens.compactMap(CoolingPresetID.init(token:))
                .filter { validIDs.contains($0) && seen.insert($0).inserted }
                .prefix(Self.maximumPinnedCount)
                .map { $0 }
        } else {
            pinnedIDs = BuiltInCoolingPreset.allCases.map { .builtIn($0) }
        }

        let percent = Self.clampedPercent(defaults.object(forKey: FanPreferenceKey.manualPercent) as? Double ?? 50)
        manualPercent = percent
        syncManualFans = defaults.object(forKey: FanPreferenceKey.syncManualFans) as? Bool ?? true
        var perFan: [Int: Double] = [:]
        for (key, value) in defaults.dictionary(forKey: FanPreferenceKey.manualFanPercents) ?? [:] {
            if let index = Int(key), let value = value as? Double { perFan[index] = Self.clampedPercent(value) }
        }
        manualFanPercents = perFan

        automaticRestoreDuration = (defaults.object(forKey: FanPreferenceKey.automaticRestoreDuration) as? Int)
            .flatMap(AutomaticRestoreDuration.init(rawValue:)) ?? .oneHour
        let behavior = defaults.string(forKey: FanPreferenceKey.launchBehavior)
            .flatMap(FanLaunchBehavior.init(rawValue:)) ?? .restoreLastMode
        launchBehavior = behavior

        var initial = Mode.automatic
        if behavior == .restoreLastMode, let saved = defaults.string(forKey: FanPreferenceKey.lastMode) {
            switch saved {
            case "manual":
                initial = .manual
            case "automatic":
                break
            default:
                if saved.hasPrefix("preset:"),
                   let id = CoolingPresetID(token: String(saved.dropFirst("preset:".count))),
                   validIDs.contains(id) {
                    initial = .preset(id)
                }
            }
        }
        mode = initial
        needsInitialApply = initial != .automatic
        launchRestoreDeadline = ProcessInfo.processInfo.systemUptime + Self.launchRestoreTimeout
        if initial != .automatic { scheduleHandBack() }
        startBackend()
    }

    // MARK: - 私有

    private func preset(for id: CoolingPresetID) -> FanPreset? {
        let title: String
        let image: String
        switch id {
        case .builtIn(let builtIn):
            title = builtIn.title
            image = builtIn.systemImage
        case .custom(let uuid):
            guard let custom = customPresets.first(where: { $0.id == uuid }) else { return nil }
            title = custom.name
            image = custom.symbol.systemImage
        }
        return FanPreset(
            id: id,
            title: title,
            systemImage: image,
            curve: curve(for: id),
            isPinned: pinnedIDs.contains(id),
            isRunning: activeMode == .preset(id)
        )
    }

    private func setMode(_ newMode: Mode) {
        pendingRequest = nil
        cancelLockoutRetry()
        lastError = nil
        needsInitialApply = false
        cancelReapply()
        if newMode != .automatic {
            // 接管风扇前先确认服务可用、曲线有温度可用，不满足就不切换，也就不用回滚
            if let problem = serviceProblem() {
                if serviceState == .notInstalled || serviceState == .requiresApproval {
                    // 记住这次请求，服务变 ready 后自动完成；中途点了别的模式就作废
                    pendingRequest = newMode
                    lastError = problem + " " + FanitoLocalization.string("Your choice will start automatically once the service is ready.")
                } else {
                    lastError = problem
                }
                return
            }
            if case .preset(let id) = newMode, currentTemperature(for: id) == nil {
                lastError = FanitoLocalization.string("No temperature reading is available for this curve.")
                return
            }
        }
        mode = newMode
        requestGeneration += 1
        pendingHandBackReason = nil
        // 上次模式要等硬件确认后才持久化（见 persistConfirmedMode）
        scheduleHandBack()
        resetCurveState()
        recomputeTargets()
        apply()
    }

    private static func persistedToken(for mode: Mode) -> String {
        switch mode {
        case .automatic: "automatic"
        case .manual: "manual"
        case .preset(let id): "preset:\(id.token)"
        }
    }

    /// 按当前模式重设「交还 macOS」的截止时间和计时。只有手动模式计时；
    /// `remaining` 用于睡眠后接着剩余时间走，睡眠时间不算在手动时长里。
    private func scheduleHandBack(remaining: TimeInterval? = nil) {
        handBackTask?.cancel()
        handBackTask = nil
        guard mode == .manual, let total = automaticRestoreDuration.seconds else {
            handBackDeadline = nil
            return
        }
        if remaining == nil { handBackRemainingAtSleep = nil }
        let seconds = remaining ?? total
        handBackDeadline = Date().addingTimeInterval(seconds)
        handBackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.selectAutomatic()
        }
    }

    /// 重新计算控制温度、曲线输出和每个风扇的目标转速。
    private func recomputeTargets() {
        switch mode {
        case .automatic:
            controlTemperature = nil
            curveOutputPercent = nil
            targetRPMs = []
        case .manual:
            controlTemperature = nil
            curveOutputPercent = nil
            targetRPMs = fans.map { rpm(forFan: $0, percent: manualPercent(forFan: $0.index)) }
        case .preset(let id):
            let profile = curve(for: id)
            if let reading = temperatureReading, let celsius = profile.sensor.temperature(in: reading) {
                // 优先用经过滞后和步长限制后的实际输出；还没有就取曲线值并记作当前输出
                let percent = appliedPercent ?? profile.percent(at: celsius)
                if appliedPercent == nil { appliedPercent = percent }
                controlTemperature = celsius
                curveOutputPercent = percent
                targetRPMs = fans.map { rpm(forFan: $0, percent: percent) }
            } else {
                controlTemperature = nil
                curveOutputPercent = appliedPercent
                targetRPMs = fans.map { fan in appliedPercent.flatMap { rpm(forFan: fan, percent: $0) } }
            }
        }
        refreshThermalDemand()
    }

    private func rpm(forFan fan: FanUsage, percent: Double) -> Double? {
        guard let minimum = fan.minimumRPM, let maximum = fan.maximumRPM else { return nil }
        return FanRPMScale.rpm(forPercent: percent, minimumRPM: minimum, maximumRPM: maximum)
    }

    // MARK: - 后端：下发、失败处理、睡眠唤醒

    private static let log = Logger(subsystem: FanitoService.appBundleID, category: "fan-control")

    /// 写入失败时怎么处理。
    private enum WritePolicy {
        /// 用户刚做的操作：失败就交还 macOS 并报错。
        case hard
        /// 预设按曲线的周期写入：连续失败 `softFailureLimit` 次才放弃。
        case soft
        /// 重新下发（唤醒、连接重置、启动恢复）：由重试任务决定何时放弃。
        case retrying
    }

    /// 预设模式连续写入失败多少次后交还 macOS。
    private static let softFailureLimit = 5
    /// 曲线连续多少步（每步 `FanCurveControlTarget.stepInterval` 秒）读不到温度就交还 macOS，约 30 秒。
    private static let missingTemperatureLimit = 15
    /// 启动时等服务和读数就绪的最长时间（秒）。
    private static let launchRestoreTimeout: TimeInterval = 30
    /// 唤醒后等这么久再重新下发：SMC 刚醒来时回答很慢。
    private static let wakeReapplyDelay: TimeInterval = 2
    /// 重新下发最多试几次。
    private static let reapplyAttempts = 3
    /// 交还失败后每隔多久重试，最多几次。
    private static let restoreRetryInterval: TimeInterval = 5
    private static let restoreRetryLimit = 5
    /// 服务状态稳定后，每隔多久在采样里顺带复查一次注册状态；等待批准时更勤。
    private static let settledServiceStatusInterval: TimeInterval = 30
    private static let pendingServiceStatusInterval: TimeInterval = 2
    /// 被 SMC 拒绝后后台重试的间隔（最后一个重复）和总时长。
    private static let lockoutRetryDelays: [TimeInterval] = [30, 60, 120, 300]
    private static let lockoutRetryWindow: TimeInterval = 3_600

    /// 启动后台通道：服务连接、睡眠唤醒、终止、回到前台。
    private func startBackend() {
        helper.onConnectionReset = { [weak self] in
            Task { @MainActor [weak self] in self?.connectionDidReset() }
        }
        powerObserver = SystemPowerObserver(name: FanitoService.appBundleID) { [weak self] event in
            // 回调在主 run loop 上，直接进入主线程隔离
            MainActor.assumeIsolated { self?.handlePowerEvent(event) }
        }
        powerObserver?.start()
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.handBackForQuit() }
        })
        // 从系统设置批准服务后回到 Fanito，立刻刷新状态
        observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshServiceStatus() }
        })
        // 打开面板或设置窗口时窗口成为 key，顺带刷新（最多每 2 秒一次）
        observers.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                      ProcessInfo.processInfo.systemUptime - self.lastServiceRefresh >= Self.pendingServiceStatusInterval
                else { return }
                self.refreshServiceStatus()
            }
        })
        refreshServiceStatus()
    }

    /// 把当前模式和 `targetRPMs` 真正下发给硬件。模式切换、手动值变化、曲线变化都会调用。
    /// 同一时刻只有一次写入在途，期间的新请求合并成最后一次；
    /// 目标没变就跳过，除非 `force`（切换模式、改曲线、唤醒、连接重置）。
    private func apply(policy: WritePolicy = .hard, force: Bool = true) {
        guard !isPausedForSleep else { return }
        if writeInFlight {
            pendingApply = (policy, force || (pendingApply?.force ?? false))
            return
        }
        switch mode {
        case .automatic:
            startRestore()
        case .manual, .preset:
            if force, case .preset = mode { appliedPercent = nil }
            // 所有入口（手动值、同步开关、曲线、模式切换、重新下发）都先按最新设置重算目标再下发，
            // 不能拿上一次采样算出的旧目标去写
            recomputeTargets()
            startWrite(policy: policy, force: force)
        }
    }

    private struct RequestToken {
        let generation: Int
        let epoch: Int
    }

    private var currentToken: RequestToken { RequestToken(generation: requestGeneration, epoch: sleepEpoch) }

    private func startWrite(policy: WritePolicy, force: Bool) {
        let token = currentToken
        var targets: [Int: Float] = [:]
        var missing: [Int] = []
        for (fan, rpm) in zip(fans, targetRPMs) {
            if let rpm, rpm.isFinite { targets[fan.index] = Float(max(rpm, 0)) } else { missing.append(fan.index + 1) }
        }
        // 一批请求必须覆盖所有风扇：缺转速或上下限的风扇不能被悄悄跳过，否则会把「只控制了一部分」当成功
        guard !targets.isEmpty, missing.isEmpty, targets.count == fans.count else {
            let message = fans.isEmpty || targets.isEmpty && missing.isEmpty
                ? FanitoLocalization.string("No fan with a known speed range was found.")
                : FanitoLocalization.format(
                    "The speed range of fan %@ is unknown, so the fans can't all be controlled.",
                    missing.map(String.init).joined(separator: ", ")
                )
            writeFailed(message: message, lockout: false, sleeping: false, policy: policy, token: token)
            return
        }
        let rounded = targets.mapValues { Int($0.rounded()) }
        var sentPercent: Double?
        if case .preset = mode { sentPercent = appliedPercent }
        if !force, rounded == lastSentTargets {
            // 硬件已经是这个转速，曲线的基准跟着更新
            confirmedPercent = sentPercent
            return
        }
        // 服务已确认可用时不必每次写入都去查系统；状态变化由定时复查发现
        if serviceState != .ready, let problem = serviceProblem() {
            writeFailed(message: problem, lockout: false, sleeping: false, policy: policy, token: token)
            return
        }

        writeInFlight = true
        isApplying = true
        controlEngaged = true
        let client = helper
        Task { [weak self] in
            do {
                try await client.setFanTargets(targets)
                self?.writeSucceeded(rounded, percent: sentPercent, token: token)
            } catch {
                let clientError = error as? HelperClientError
                self?.writeFailed(
                    message: clientError?.userMessage ?? error.localizedDescription,
                    lockout: clientError?.indicatesSMCWriteLockout ?? false,
                    sleeping: clientError?.isSystemSleeping ?? false,
                    policy: policy,
                    token: token
                )
            }
        }
    }

    private func writeSucceeded(_ rounded: [Int: Int], percent: Double?, token: RequestToken) {
        // 睡眠前发出的写入：服务在睡眠前已交还，这次成功不代表现在的状态
        guard token.epoch == sleepEpoch else {
            finishWrite()
            return
        }
        isControlling = true
        // 写入期间用户已经换了请求：硬件确实被接管了，但这次结果不记，后面排队的请求会重新下发
        guard token.generation == requestGeneration else {
            finishWrite()
            return
        }
        if mode != .automatic {
            lastSentTargets = rounded
            confirmedPercent = percent
            activeMode = mode
            persistConfirmedMode()
        }
        consecutiveWriteFailures = 0
        lastError = nil
        finishWrite()
    }

    private func writeFailed(
        message: String, lockout: Bool, sleeping: Bool, policy: WritePolicy, token: RequestToken
    ) {
        // 写入失败时服务已把所有风扇交还 macOS，之前写入的目标都不再有效
        lastSentTargets = nil
        confirmedPercent = nil
        appliedPercent = nil
        // 服务写失败时已整机回滚到 macOS
        activeMode = .automatic
        if sleeping {
            // Mac 正在睡眠，风扇在 macOS 手里；醒来后会重新下发，不算失败也不报错
            Self.log.notice("Write refused: the Mac is going to sleep")
            finishWrite()
            return
        }
        // 旧请求或睡眠前的失败不能退回自动，更不能丢掉后来的请求
        guard token.epoch == sleepEpoch, token.generation == requestGeneration else {
            Self.log.notice("Ignored a stale failed write: \(message, privacy: .public)")
            finishWrite()
            return
        }
        Self.log.error("Fan write failed: \(message, privacy: .public)")
        lastWriteWasLockout = lockout
        switch policy {
        case .hard:
            finishWrite(keepBusy: true)
            giveUp(message: message, lockout: lockout)
            return
        case .soft:
            consecutiveWriteFailures += 1
            lastError = message
            if consecutiveWriteFailures >= Self.softFailureLimit {
                finishWrite(keepBusy: true)
                giveUp(message: message, lockout: lockout)
                return
            }
        case .retrying:
            lastError = message
        }
        finishWrite()
    }

    /// 一次写入结束；期间如果又有新请求，接着做最新的一次。
    private func finishWrite(keepBusy: Bool = false) {
        writeInFlight = false
        isApplying = false
        guard !keepBusy, let pending = pendingApply else { return }
        pendingApply = nil
        apply(policy: pending.policy, force: pending.force)
    }

    /// 放弃接管：回到自动、显示原因，并让服务再交还一次；确认交还后才告诉用户「已交还」。
    /// 被 SMC 拒绝（解锁一直不成功等）时，在后台按退避间隔自动重试原来的模式。
    private func giveUp(message: String, lockout: Bool) {
        let resumable = mode
        // 后台重试里的失败由重试循环自己接着走，不能取消它
        if !inLockoutAttempt { cancelLockoutRetry(keepAttempt: true) }
        cancelReapply()
        mode = .automatic
        requestGeneration += 1
        handBackTask?.cancel()
        handBackTask = nil
        handBackDeadline = nil
        pendingApply = nil
        lastSentTargets = nil
        resetCurveState()
        recomputeTargets()
        if inLockoutAttempt {
            // 后台重试中失败，不弹错误，由重试循环继续
            pendingHandBackReason = nil
            startRestore()
            return
        }
        lastError = message
        pendingHandBackReason = message
        startRestore()
        if lockout, resumable != .automatic { startLockoutRetry(resuming: resumable) }
    }

    /// 硬件确认已经在 macOS 手里：更新状态，并把放弃接管的结果告诉用户。
    private func confirmHandedBack() {
        controlEngaged = false
        isControlling = false
        activeMode = .automatic
        lastSentTargets = nil
        confirmedPercent = nil
        if mode == .automatic { persistConfirmedMode() }
        if let reason = pendingHandBackReason {
            pendingHandBackReason = nil
            lastError = FanitoLocalization.format("%@ The fans were handed back to macOS.", reason)
        }
        refreshLockoutNotice()
    }

    private func startRestore() {
        // 没接管过就没有可交还的，也不必连服务
        guard controlEngaged else {
            confirmHandedBack()
            return
        }
        guard !writeInFlight else {
            pendingApply = (.hard, true)
            return
        }
        // 服务没注册就没有在跑的服务进程，注销时它已先交还（收到 SIGTERM 的交还路径）
        guard serviceManager.refresh() == .enabled else {
            confirmHandedBack()
            return
        }
        writeInFlight = true
        isApplying = true
        let client = helper
        Task { [weak self] in
            do {
                try await client.restoreAutomatic()
                self?.restoreSucceeded()
            } catch {
                self?.restoreFailed((error as? HelperClientError)?.userMessage ?? error.localizedDescription)
            }
        }
    }

    private func restoreSucceeded() {
        restoreRetryCount = 0
        confirmHandedBack()
        finishWrite()
    }

    private func restoreFailed(_ reason: String) {
        // 交还没确认：isControlling 保持原样，不说「已交还」
        pendingHandBackReason = nil
        lastError = FanitoLocalization.format("Couldn't hand the fans back to macOS: %@", reason)
        finishWrite()
        // 连接被拆掉时服务会自己交还；这里每隔几秒再请求一次，直到成功
        guard mode == .automatic, restoreRetryCount < Self.restoreRetryLimit else { return }
        restoreRetryCount += 1
        restoreRetryTask?.cancel()
        restoreRetryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.restoreRetryInterval))
            guard !Task.isCancelled, let self, mode == .automatic, controlEngaged else { return }
            apply()
        }
    }

    /// 硬件确认生效后才记下「上次模式」，下次启动据此恢复。
    private func persistConfirmedMode() {
        UserDefaults.standard.set(Self.persistedToken(for: mode), forKey: FanPreferenceKey.lastMode)
    }

    private func waitForWriteToFinish(timeout: TimeInterval = 5) async {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while writeInFlight, ProcessInfo.processInfo.systemUptime < deadline {
            // 任务被取消就立即退出，不能吞掉取消后继续空转
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
    }

    // MARK: 曲线周期评估

    /// 清掉曲线的运行状态。
    private func resetCurveState() {
        appliedPercent = nil
        confirmedPercent = nil
        missingTemperatureSteps = 0
        consecutiveWriteFailures = 0
        lastCurveStepUptime = 0
    }

    /// 预设（曲线）模式下每次采样调用：按 `stepInterval` 的节奏评估一次，
    /// 经滞后和步长限制得到目标，变化够大才下发。
    private func stepCurve(for id: CoolingPresetID) {
        let now = ProcessInfo.processInfo.systemUptime
        // 采样可能比评估更密（面板打开时 0.5 秒），只按评估节奏走
        guard now - lastCurveStepUptime >= FanCurveControlTarget.stepInterval - 0.1, !writeInFlight else {
            recomputeTargets()
            return
        }
        lastCurveStepUptime = now
        let profile = curve(for: id)
        guard let celsius = currentTemperature(for: id) else {
            missingTemperatureSteps += 1
            recomputeTargets()
            if missingTemperatureSteps >= Self.missingTemperatureLimit {
                giveUp(
                    message: FanitoLocalization.string("The temperature sensor is unavailable."),
                    lockout: false
                )
            }
            return
        }
        missingTemperatureSteps = 0
        let target = FanCurveControlTarget.percent(
            profile: profile, temperature: celsius, previous: confirmedPercent, force: false
        )
        guard FanCurveControlTarget.shouldApply(
            target: target, previous: confirmedPercent, profile: profile, force: false
        ) else {
            recomputeTargets()
            return
        }
        appliedPercent = target
        recomputeTargets()
        apply(policy: .soft, force: false)
    }

    private func currentTemperature(for id: CoolingPresetID) -> Double? {
        guard let reading = temperatureReading else { return nil }
        return curve(for: id).sensor.temperature(in: reading)
    }

    /// 让采样器知道现在需要多频繁地读温度：只有预设在跑时才加快。
    private func refreshThermalDemand() {
        var demand = FanThermalDemand.Demand()
        if case .preset(let id) = mode {
            demand.needsLiveChipTemperature = true
            demand.needsLiveSSDTemperature = curve(for: id).sensor == .ssd
        }
        FanThermalDemand.set(demand)
    }

    // MARK: 服务状态

    /// 采样时顺带复查服务状态：等待批准时每 2 秒，其余 30 秒；
    /// 每次复查只读系统里的注册状态，很便宜。
    private func pollServiceStatus() {
        let interval = serviceState == .requiresApproval
            ? Self.pendingServiceStatusInterval : Self.settledServiceStatusInterval
        guard ProcessInfo.processInfo.systemUptime - lastServiceRefresh >= interval else { return }
        refreshServiceStatus()
    }

    /// 注册状态是已启用时，连一下服务确认它真的在跑，并核对它是不是当前这份 App 带的版本。
    private func verifyService() {
        guard !isVerifyingService else { return }
        isVerifyingService = true
        serviceState = .checking
        let client = helper
        Task { [weak self] in
            var build: String?
            var failure: String?
            do {
                build = try await client.runningBuild()
            } catch {
                failure = (error as? HelperClientError)?.userMessage ?? error.localizedDescription
            }
            self?.finishVerifying(build: build, failure: failure)
        }
    }

    private func finishVerifying(build: String?, failure: String?) {
        isVerifyingService = false
        if let failure {
            serviceState = .unavailable(failure)
            return
        }
        // App 更新或换位置后，旧版服务进程还在跑，重新注册一次换成新版（每次启动最多一次）
        if !serviceMigrationAttempted, serviceManager.needsReRegistration(runningBuild: build) {
            serviceMigrationAttempted = true
            serviceState = .checking
            isVerifyingService = true
            Task { [weak self] in
                guard let self else { return }
                var failure: String?
                do {
                    try await serviceManager.reRegister()
                } catch {
                    failure = Self.describe(error, FanitoLocalization.string("Couldn't update the fan control service:"))
                }
                isVerifyingService = false
                if let failure {
                    serviceState = .unavailable(failure)
                    return
                }
                refreshServiceStatus()
            }
            return
        }
        serviceManager.markCurrentBundleRegistered()
        serviceState = .ready
        // 用户之前请求过、当时服务没就绪的模式，现在补做（期间点过别的模式就已作废）
        if let pending = pendingRequest, mode == .automatic {
            pendingRequest = nil
            setMode(pending)
            return
        }
        // 服务刚变得可用：之前没能下发的模式现在补上
        if mode != .automatic, lastSentTargets == nil, !isPausedForSleep, !needsInitialApply {
            scheduleReapply(after: 0)
        }
    }

    /// 不可用时的原因（不可用返回文案，可用返回 nil）。读系统里的最新注册状态。
    private func serviceProblem() -> String? {
        switch serviceManager.refresh() {
        case .enabled:
            return nil
        case .requiresApproval:
            serviceState = .requiresApproval
            return FanitoLocalization.string("The fan control service is waiting for your approval in System Settings > Login Items.")
        case .notRegistered:
            serviceState = .notInstalled
            return FanitoLocalization.string("The fan control service isn't installed. Install it in Settings to control the fans.")
        case .unavailable:
            return FanitoLocalization.string("The system reported an unknown service status.")
        }
    }

    /// 错误文案：前缀加上系统给的原因和错误码。
    private static func describe(_ error: Error, _ prefix: String) -> String {
        let nsError = error as NSError
        return FanitoLocalization.format(
            "%@ %@ (%@ %d)", prefix, nsError.localizedDescription, nsError.domain, nsError.code
        )
    }

    // MARK: 启动恢复、连接重置、睡眠唤醒

    /// 启动后第一次拿到风扇信息时，按「启动行为」恢复上次的模式。
    private func restoreLastModeAtLaunch() {
        // 依赖没就绪就继续等（服务变 ready、风扇和温度读数到达），不碰保存的模式
        var waiting: String?
        if fans.isEmpty {
            waiting = FanitoLocalization.string("No fan with a known speed range was found.")
        } else if let problem = serviceProblem() {
            waiting = problem
        } else if case .preset(let id) = mode, currentTemperature(for: id) == nil {
            waiting = FanitoLocalization.string("No temperature reading is available for this curve.")
        }
        if let waiting {
            guard ProcessInfo.processInfo.systemUptime >= launchRestoreDeadline else { return }
            // 等到超时放弃：这次先留在自动，保存的上次模式不覆盖；
            // 服务没装或等批准的话，服务一就绪就接着恢复。
            needsInitialApply = false
            if serviceState == .notInstalled || serviceState == .requiresApproval { pendingRequest = mode }
            mode = .automatic
            handBackTask?.cancel()
            handBackDeadline = nil
            recomputeTargets()
            lastError = waiting
            return
        }
        needsInitialApply = false
        resetCurveState()
        recomputeTargets()
        scheduleReapply(after: 0)
    }

    /// 服务连接被拆掉（回复超时或服务进程中断）：服务重启后不记得任何模式，重新下发。
    private func connectionDidReset() {
        lastSentTargets = nil
        guard mode != .automatic, !isPausedForSleep else { return }
        scheduleReapply(after: 0.5)
    }

    /// 重新下发当前模式：最多试 `reapplyAttempts` 次，间隔 2 秒，全失败才放弃。
    /// 唤醒后第一次写入可能超时，所以要重试。
    private func scheduleReapply(after delay: TimeInterval) {
        cancelReapply()
        let epoch = reapplyEpoch
        isReapplying = true
        reapplyTask = Task { [weak self] in
            defer { if let self, reapplyEpoch == epoch { isReapplying = false } }
            for attempt in 0..<Self.reapplyAttempts {
                try? await Task.sleep(for: .seconds(attempt == 0 ? delay : Self.wakeReapplyDelay))
                guard let self, !Task.isCancelled, !isPausedForSleep, mode != .automatic else { return }
                if lastSentTargets != nil { return }
                if writeInFlight { await waitForWriteToFinish(timeout: 40) }
                guard !Task.isCancelled, mode != .automatic else { return }
                apply(policy: .retrying, force: true)
                await waitForWriteToFinish(timeout: 40)
                if lastSentTargets != nil || mode == .automatic { return }
            }
            guard let self, !Task.isCancelled, mode != .automatic else { return }
            giveUp(message: lastError ?? FanitoLocalization.string("Fan control failed."), lockout: lastWriteWasLockout)
        }
    }

    private func cancelReapply() {
        reapplyTask?.cancel()
        reapplyTask = nil
        reapplyEpoch += 1
        isReapplying = false
    }

    func handlePowerEvent(_ event: SystemPowerEvent) {
        switch event {
        case .willSleep:
            // 服务自己会在睡眠前交还风扇并拒绝睡眠中的写入；这边暂停下发和手动倒计时
            isPausedForSleep = true
            sleepEpoch += 1
            cancelReapply()
            pendingApply = nil
            lastSentTargets = nil
            appliedPercent = nil
            confirmedPercent = nil
            if handBackRemainingAtSleep == nil, let deadline = handBackDeadline {
                handBackRemainingAtSleep = max(0, deadline.timeIntervalSinceNow)
            }
            handBackTask?.cancel()
            handBackTask = nil
        case .didWake(.dark):
            // 合盖后台唤醒（Power Nap 等）继续暂停，免得曲线在回去睡之前又抢走 SMC
            break
        case .didWake(.full):
            guard isPausedForSleep else { return }
            isPausedForSleep = false
            if let remaining = handBackRemainingAtSleep {
                handBackRemainingAtSleep = nil
                scheduleHandBack(remaining: remaining)
            }
            restartLockoutRetryBackoff()
            if mode != .automatic { scheduleReapply(after: Self.wakeReapplyDelay) }
        }
    }

    // MARK: 被 SMC 拒绝后的后台重试

    /// 持续被 SMC 拒绝时，等一会儿再试原来的模式：睡眠唤醒后的拒绝常常几分钟后自己消失。
    private func startLockoutRetry(resuming resumable: Mode) {
        lockoutResumable = resumable
        lockoutReason = lastError
        lockoutStartedUptime = ProcessInfo.processInfo.systemUptime
        lockoutAttempts = 0
        lockoutNextDelay = Self.lockoutRetryDelays[0]
        refreshLockoutNotice()
        runLockoutRetryLoop()
    }

    private func runLockoutRetryLoop() {
        lockoutTask?.cancel()
        guard let resumable = lockoutResumable else { return }
        lockoutTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                let delay = Self.lockoutRetryDelays[min(lockoutAttempts, Self.lockoutRetryDelays.count - 1)]
                let elapsed = ProcessInfo.processInfo.systemUptime - lockoutStartedUptime
                guard elapsed + delay <= Self.lockoutRetryWindow else {
                    lockoutResumable = nil
                    lastError = FanitoLocalization.string("The SMC still refuses fan writes. Restarting your Mac clears it.")
                    return
                }
                lockoutNextDelay = delay
                refreshLockoutNotice()
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                lockoutAttempts += 1
                // 没空（正在睡眠、写入在途、用户已经切了别的）就等下一轮
                guard mode == .automatic, !isPausedForSleep, !writeInFlight, serviceProblem() == nil else { continue }
                if await tryResume(resumable) { return }
            }
        }
    }

    /// 悄悄试一次：成功就恢复原模式，失败不弹错误。
    private func tryResume(_ resumable: Mode) async -> Bool {
        if case .preset(let id) = resumable, preset(for: id) == nil || currentTemperature(for: id) == nil { return false }
        inLockoutAttempt = true
        defer { inLockoutAttempt = false }
        mode = resumable
        requestGeneration += 1
        resetCurveState()
        recomputeTargets()
        apply(policy: .hard, force: true)
        await waitForWriteToFinish(timeout: 40)
        guard mode == resumable else { return false }
        lockoutResumable = nil
        lockoutReason = nil
        lastError = nil
        scheduleHandBack()
        return true
    }

    /// 在提示里写明原因、是否已交还、多久后自动重试。
    private func refreshLockoutNotice() {
        guard lockoutResumable != nil, let reason = lockoutReason, !inLockoutAttempt else { return }
        var text = reason
        if !controlEngaged { text = FanitoLocalization.format("%@ The fans were handed back to macOS.", reason) }
        lastError = text + " " + FanitoLocalization.format(
            "Fanito will retry automatically in about %d seconds.", Int(lockoutNextDelay)
        )
    }

    private func restartLockoutRetryBackoff() {
        guard lockoutResumable != nil else { return }
        lockoutAttempts = 0
        runLockoutRetryLoop()
    }

    private func cancelLockoutRetry(keepAttempt: Bool = false) {
        lockoutTask?.cancel()
        lockoutTask = nil
        if !keepAttempt {
            // 取消重试时撤掉「会自动重试」的提示
            if lockoutResumable != nil { lastError = nil }
            lockoutResumable = nil
            lockoutReason = nil
        }
    }

    private func persistManual() {
        let defaults = UserDefaults.standard
        defaults.set(manualPercent, forKey: FanPreferenceKey.manualPercent)
        defaults.set(syncManualFans, forKey: FanPreferenceKey.syncManualFans)
        defaults.set(
            Dictionary(uniqueKeysWithValues: manualFanPercents.map { (String($0.key), $0.value) }),
            forKey: FanPreferenceKey.manualFanPercents
        )
    }

    private func persistPinned() {
        UserDefaults.standard.set(pinnedIDs.map(\.token), forKey: FanPreferenceKey.pinnedPresets)
    }

    private func persistBuiltInCurves() {
        let payload = Dictionary(uniqueKeysWithValues: builtInCurves.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: FanPreferenceKey.builtInCurves)
        }
    }

    private static func clampedPercent(_ percent: Double) -> Double {
        min(max(percent, 0), 100)
    }
}
