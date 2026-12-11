import Foundation
import UserNotifications

@MainActor
final class AlertMonitor {
    /// A single 0.5s sample over the line is noise — a build, a page load — and
    /// alerting on it turns every burst into a banner. The limit has to hold for
    /// this long before it counts.
    private static let sustainInterval: TimeInterval = 30

    private var activeAlerts: Set<String> = []
    private var lastNotification: [String: Date] = [:]
    private var exceededSince: [String: Date] = [:]

    private var alertsEnabled = false
    private var repeatAlerts = false
    private var alertSounds = true
    private var cpuThreshold = 85.0
    private var memoryThreshold = 90.0
    private var temperatureThreshold = 80.0
    private var diskThreshold = 90.0
    private var defaultsObserver: NSObjectProtocol?

    init() {
        reloadPreferences()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadPreferences() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    private func reloadPreferences() {
        let defaults = UserDefaults.standard
        alertsEnabled = defaults.bool(forKey: PreferenceKey.notificationAlerts)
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

    func evaluate(_ snapshot: SystemSnapshot) {
        guard alertsEnabled else {
            if !activeAlerts.isEmpty || !exceededSince.isEmpty || !lastNotification.isEmpty {
                activeAlerts.removeAll()
                lastNotification.removeAll()
                exceededSince.removeAll()
            }
            return
        }

        evaluate(
            id: "cpu",
            titleKey: "CPU usage is high",
            value: snapshot.cpu.total,
            threshold: cpuThreshold
        )
        evaluate(
            id: "memory",
            titleKey: "Memory usage is high",
            value: snapshot.memory.usedPercent,
            threshold: memoryThreshold
        )
        if let temperature = snapshot.power.cpuTemperatureCelsius {
            evaluate(
                id: "temperature",
                titleKey: "CPU temperature is high",
                value: temperature,
                threshold: temperatureThreshold,
                unit: "°C"
            )
        } else {
            reset("temperature")
        }
        evaluate(
            id: "disk",
            titleKey: "System disk is nearly full",
            value: snapshot.volumes.first { $0.mountPath == "/" }?.usedPercent ?? 0,
            threshold: diskThreshold
        )
    }

    private func evaluate(
        id: String,
        titleKey: String,
        value: Double,
        threshold: Double,
        unit: String = "%"
    ) {
        guard value >= threshold else {
            reset(id)
            return
        }

        let now = Date()
        let since = exceededSince[id] ?? now
        exceededSince[id] = since
        guard now.timeIntervalSince(since) >= Self.sustainInterval else { return }

        let canRepeat = repeatAlerts && now.timeIntervalSince(lastNotification[id] ?? .distantPast) >= 300
        guard !activeAlerts.contains(id) || canRepeat else { return }

        activeAlerts.insert(id)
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
        let request = UNNotificationRequest(identifier: "fanito.\(id).\(now.timeIntervalSince1970)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    private func reset(_ id: String) {
        activeAlerts.remove(id)
        lastNotification.removeValue(forKey: id)
        exceededSince.removeValue(forKey: id)
    }
}
