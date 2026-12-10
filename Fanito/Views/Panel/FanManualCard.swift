import SwiftUI

/// 手动模式的调速区：固定百分比滑块、两个风扇一起调、交还 macOS
struct FanManualCard: View {
    @EnvironmentObject private var fanController: FanController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if fanController.syncManualFans || fanController.fans.count < 2 {
                FanPercentRow(
                    label: nil,
                    percent: fanController.manualPercent,
                    rpmText: { rpmText(for: fanController.fans, percent: $0) },
                    commit: { fanController.setManualPercent($0) }
                )
            } else {
                VStack(spacing: 8) {
                    ForEach(fanController.fans) { fan in
                        let percent = fanController.manualPercent(forFan: fan.index)
                        FanPercentRow(
                            label: FanLabel.title(for: fan, count: fanController.fans.count),
                            percent: percent,
                            rpmText: { rpmText(for: [fan], percent: $0) },
                            commit: { fanController.setManualPercent($0, forFan: fan.index) }
                        )
                    }
                }
            }

            if fanController.fans.count > 1 {
                HStack {
                    Text(FanitoLocalization.string("Adjust both fans together"))
                    Spacer(minLength: 8)
                    Toggle("", isOn: Binding(
                        get: { fanController.syncManualFans },
                        set: { fanController.setSyncManualFans($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .tint(FanitoPalette.green)
                    .fanitoHoverHighlight(in: Capsule(), outset: 3)
                    .fanitoPointingHand()
                }
                .font(.system(size: 12))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
                .padding(.top, 6)
            }

            HStack(spacing: 6) {
                Text(FanitoLocalization.string("Hand back to macOS"))
                if let deadline = fanController.handBackDeadline {
                    Text("·")
                    Text(deadline, style: .timer)
                        .monospacedDigit()
                        .foregroundStyle(FanitoPalette.foreground)
                }
                Spacer(minLength: 8)
                Picker("", selection: $fanController.automaticRestoreDuration) {
                    ForEach(AutomaticRestoreDuration.allCases) { option in
                        Text(option.title).tag(option)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .controlSize(.small)
                .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 6, style: .continuous), outset: 2)
                .fanitoPointingHand()
            }
            .font(.system(size: 12))
            .foregroundStyle(FanitoPalette.foregroundSecondary)
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// 「约 3150 · 3450 rpm」；读不到范围的风扇不列
    private func rpmText(for fans: [FanUsage], percent: Double) -> String {
        let values = fans.compactMap { fan -> String? in
            guard let low = fan.minimumRPM, let high = fan.maximumRPM else { return nil }
            return PanelFormat.rpm(FanController.rpm(forPercent: percent, minimumRPM: low, maximumRPM: high))
        }
        return values.isEmpty ? "" : FanitoLocalization.format("About %@ rpm", values.joined(separator: " · "))
    }
}

/// 一行「固定在 N%」加滑块；拖动时只更新显示，松手才下发
private struct FanPercentRow: View {
    let label: String?
    let percent: Double
    let rpmText: (Double) -> String
    let commit: (Double) -> Void
    @State private var draft: Double?

    var body: some View {
        let shown = draft ?? percent
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if let label {
                    Text(label)
                    Text("·")
                }
                Text(FanitoLocalization.string("Fixed at"))
                Text(PanelFormat.percent(shown))
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(FanitoPalette.foreground)
                Spacer(minLength: 8)
                Text(rpmText(shown))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.system(size: 12))
            .foregroundStyle(FanitoPalette.foregroundSecondary)

            Slider(
                value: Binding(get: { draft ?? percent }, set: { draft = $0 }),
                in: 0...100,
                step: 1
            ) { editing in
                if !editing, let value = draft {
                    commit(value)
                    draft = nil
                }
            }
            .tint(FanitoPalette.green)
            .controlSize(.small)
            .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 6, style: .continuous), outset: 3)
            .fanitoPointingHand()
            .accessibilityLabel(FanitoLocalization.string("Manual fan speed"))
        }
    }
}

/// 风扇在面板里的叫法：双风扇「左 / 右风扇」，单风扇「风扇」，更多时带序号
enum FanLabel {
    static func title(for fan: FanUsage, count: Int) -> String {
        switch count {
        case 1: FanitoLocalization.string("Fan")
        case 2: FanitoLocalization.string(fan.name)
        default: FanitoLocalization.format("Fan %d", fan.index + 1)
        }
    }
}
