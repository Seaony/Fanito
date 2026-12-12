import Foundation
import UserNotifications

@MainActor
final class AlertMonitor {
    private static let sustainInterval: TimeInterval = 30
    private let defaults: UserDefaults
    private let send: (UNNotificationRequest) -> Void
    private var lastNotification: [String: TimeInterval] = [:]
    private var exceededSince: [String: TimeInterval] = [:]

    /// 只在确认持续越线期间加快复查，避免长期高占用让采样一直提频。
    var needsTemperatureRefresh: Bool { exceededSince["temperature"] != nil && lastNotification["temperature"] == nil }
    var needsVolumeRefresh: Bool { exceededSince["disk"] != nil && lastNotification["disk"] == nil }

    private var alertsEnabled = false
    private var repeatAlerts = false
    private var alertSounds = true
    private var cpuThreshold = 85.0 {
        didSet { if cpuThreshold != oldValue { reset("cpu") } }
    }
    private var memoryThreshold = 90.0 {
        didSet { if memoryThreshold != oldValue { reset("memory") } }
    }
    private var temperatureThreshold = 80.0 {
        didSet { if temperatureThreshold != oldValue { reset("temperature") } }
    }
    private var diskThreshold = 90.0 {
        didSet { if diskThreshold != oldValue { reset("disk") } }
    }
    private var defaultsObserver: NSObjectProtocol?

    init(
        defaults: UserDefaults = .standard,
        send: @escaping (UNNotificationRequest) -> Void = { UNUserNotificationCenter.current().add($0) }
    ) {
        self.defaults = defaults
        self.send = send
        reloadPreferences()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPreferences() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    private func reloadPreferences() {
        alertsEnabled = defaults.bool(forKey: PreferenceKey.notificationAlerts)
        if !alertsEnabled { resetAfterSleep() }
        repeatAlerts = defaults.bool(forKey: PreferenceKey.repeatAlerts)
        alertSounds = defaults.object(forKey: PreferenceKey.alertSounds) == nil
            ? true : defaults.bool(forKey: PreferenceKey.alertSounds)
        let cpu = defaults.double(forKey: PreferenceKey.cpuAlertThreshold)
        cpuThreshold = cpu == 0 ? 85 : cpu
        let memory = defaults.double(forKey: PreferenceKey.memoryAlertThreshold)
        memoryThreshold = memory == 0 ? 90 : memory
        let temp = defaults.double(forKey: PreferenceKey.temperatureAlertThreshold)
        temperatureThreshold = temp == 0 ? 80 : temp
        let disk = defaults.double(forKey: PreferenceKey.diskAlertThreshold)
        diskThreshold = disk == 0 ? 90 : disk
    }

    func resetAfterSleep() {
        lastNotification.removeAll()
        exceededSince.removeAll()
    }

    func evaluate(_ snapshot: SystemSnapshot, now: TimeInterval) {
        guard alertsEnabled else { return }

        evaluate(
            id: "cpu",
            titleKey: "CPU usage is high",
            value: snapshot.cpu.total,
            threshold: cpuThreshold,
            now: now
        )
        evaluate(
            id: "memory",
            titleKey: "Memory usage is high",
            value: snapshot.memory.usedPercent,
            threshold: memoryThreshold,
            now: now
        )
        evaluateTemperature(snapshot, now: now)
        if snapshot.didSampleVolume {
            evaluate(
                id: "disk",
                titleKey: "System disk is nearly full",
                value: snapshot.volumes.first { $0.mountPath == "/" }?.usedPercent,
                threshold: diskThreshold,
                now: now
            )
        }
    }

    /// 温控单独补采时只检查温度，快照缓存不能证明读数持续越线。
    func evaluateTemperature(_ snapshot: SystemSnapshot, now: TimeInterval) {
        guard alertsEnabled, snapshot.didSampleChip else { return }
        evaluate(
            id: "temperature",
            titleKey: "CPU temperature is high",
            value: snapshot.power.cpuTemperatureCelsius,
            threshold: temperatureThreshold,
            now: now,
            unit: "°C"
        )
    }

    private func evaluate(
        id: String,
        titleKey: String,
        value: Double?,
        threshold: Double,
        now: TimeInterval,
        unit: String = "%"
    ) {
        guard let value, value >= threshold else {
            reset(id)
            return
        }

        guard let since = exceededSince[id] else {
            exceededSince[id] = now
            return
        }
        guard now - since >= Self.sustainInterval else { return }

        if let last = lastNotification[id], !repeatAlerts || now - last < 300 { return }
        lastNotification[id] = now

        let content = UNMutableNotificationContent()
        content.title = FanitoLocalization.string(titleKey)
        content.body = FanitoLocalization.format(
            "Now at %@%@; the configured threshold is %@%@.",
            // 向下取整，和设置里的「现在」一致
            String(Int(value.rounded(.down))),
            unit,
            String(Int(threshold.rounded())),
            unit
        )
        if alertSounds {
            content.sound = .default
        }
        send(UNNotificationRequest(identifier: "fanito.\(id).\(now)", content: content, trigger: nil))
    }

    private func reset(_ id: String) {
        lastNotification.removeValue(forKey: id)
        exceededSince.removeValue(forKey: id)
    }
}
