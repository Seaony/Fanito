import SwiftUI
import UserNotifications

/// 「提醒」页：先开通知，再设四项阈值。阈值只在开着通知横幅时生效，关着时整块置灰。
struct AlertSettings: View {
    @EnvironmentObject private var monitor: SystemMonitor
    @AppStorage(PreferenceKey.cpuAlertThreshold) private var cpuThreshold = 85.0
    @AppStorage(PreferenceKey.memoryAlertThreshold) private var memoryThreshold = 90.0
    @AppStorage(PreferenceKey.diskAlertThreshold) private var diskThreshold = 90.0
    @AppStorage(PreferenceKey.temperatureAlertThreshold) private var temperatureThreshold = 80.0
    @AppStorage(PreferenceKey.notificationAlerts) private var notificationAlerts = false
    @AppStorage(PreferenceKey.alertSounds) private var alertSounds = true
    @AppStorage(PreferenceKey.repeatAlerts) private var repeatAlerts = false
    @State private var notificationError: String?

    var body: some View {
        FanitoSettingsForm {
            FanitoFormSection(title: FanitoLocalization.string("Notifications")) {
                Toggle(isOn: Binding(get: { notificationAlerts }, set: updateNotifications)) {
                    FanitoSettingsRowLabel(
                        title: FanitoLocalization.string("Notification banner"),
                        detail: FanitoLocalization.string("Uses a system notification when a reading stays at or above its threshold below for 30 seconds")
                    )
                }
                Toggle(FanitoLocalization.string("Play sound"), isOn: $alertSounds)
                    .disabled(!notificationAlerts)
                Toggle(FanitoLocalization.string("Repeat every 5 min"), isOn: $repeatAlerts)
                    .disabled(!notificationAlerts)
            } footer: {
                if let notificationError {
                    Text(FanitoLocalization.string(notificationError))
                        .foregroundStyle(FanitoSettingsTheme.error)
                }
            }

            VStack(alignment: .leading, spacing: FanitoSettingsSpace.sm) {
                FanSectionHeader(title: FanitoLocalization.string("Thresholds")) { EmptyView() }
                thresholdGrid
                if let footnote {
                    Text(footnote)
                        .font(.system(size: 12))
                        .foregroundStyle(FanitoSettingsTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, FanitoSettingsSpace.xs)
                }
            }
        }
        .fanitoAnimation(value: notificationError)
        .fanitoAnimation(value: notificationAlerts)
    }

    /// 曲线图只画低于 100°C 的提醒线，设到 100°C 时不再说会标出来
    private var footnote: String? {
        if !notificationAlerts {
            return FanitoLocalization.string("Turn on the notification banner above for these thresholds to take effect.")
        }
        guard temperatureThreshold < FanCurveProfile.maximumCelsius else { return nil }
        return FanitoLocalization.string(
            "Fan curves whose temperature source includes the CPU also mark the CPU temperature threshold."
        )
    }

    // MARK: - 阈值四宫格

    /// 「现在」用的读数和提醒实际比较的值一致（见 AlertMonitor）
    private var thresholdGrid: some View {
        let snapshot = monitor.snapshot
        let rootVolume = snapshot.volumes.first { $0.mountPath == "/" }
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                thresholdCell("CPU load", now: snapshot.cpu.total, value: $cpuThreshold)
                divider
                thresholdCell("Memory used", now: snapshot.memory.usedPercent, value: $memoryThreshold)
            }
            .fixedSize(horizontal: false, vertical: true)
            FanitoSeparator()
            HStack(spacing: 0) {
                thresholdCell(
                    "CPU temperature", unit: "°C", now: snapshot.power.cpuTemperatureCelsius, value: $temperatureThreshold
                )
                divider
                thresholdCell("Disk space used", hint: "boot volume", now: rootVolume?.usedPercent, value: $diskThreshold)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .fanitoCard(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .opacity(notificationAlerts ? 1 : 0.45)
        .disabled(!notificationAlerts)
    }

    private var divider: some View {
        Rectangle().fill(FanitoSettingsTheme.border).frame(width: 0.5)
    }

    /// 一格：左边名字和现在的读数，右边大数字加上下箭头（20–100，步长 5）
    private func thresholdCell(
        _ title: String,
        hint: String? = nil,
        unit: String = "%",
        now: Double?,
        value: Binding<Double>
    ) -> some View {
        // 向下取整：89.8% 还没到 90% 的阈值，不显示成 90%
        let nowText = FanitoLocalization.format("Now %@", now.map { "\(Int($0.rounded(.down)))\(unit)" } ?? "—")
        let detail = [hint.map { FanitoLocalization.string($0) }, nowText].compactMap { $0 }.joined(separator: " · ")
        let valueText = "\(Int(value.wrappedValue))\(unit)"
        return HStack(spacing: FanitoSettingsSpace.md) {
            VStack(alignment: .leading, spacing: FanitoSettingsSpace.xs) {
                Text(FanitoLocalization.string(title))
                    .font(.system(size: 13))
                    .foregroundStyle(FanitoSettingsTheme.primaryText)
                Text(detail)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
            Text(valueText)
                .font(.system(size: 24, weight: .semibold).monospacedDigit())
                .foregroundStyle(FanitoSettingsTheme.primaryText)
                .fanitoNumericTransition(value.wrappedValue)
            Stepper(FanitoLocalization.string(title), value: value, in: 20...100, step: 5)
                .labelsHidden()
                .fixedSize()
                .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 6, style: .continuous), isEnabled: notificationAlerts, outset: 2)
                .fanitoPointingHand(notificationAlerts)
                .accessibilityValue(valueText)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func updateNotifications(_ isEnabled: Bool) {
        guard isEnabled else {
            notificationAlerts = false
            notificationError = nil
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
            Task { @MainActor in
                notificationAlerts = granted
                notificationError = error?.localizedDescription
                    ?? (granted ? nil : "Notification permission was not granted.")
            }
        }
    }
}
