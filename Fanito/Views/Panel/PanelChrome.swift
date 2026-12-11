import AppKit
import SwiftUI

/// 面板头部一行：左边图标和名字，右边版本号；Sparkle 查到新版本时写「有新版本」，点了走更新
struct PanelHeader: View {
    @EnvironmentObject private var updates: UpdateController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        // 图标四周自带约 2pt 透明边，间距 4 看上去约 6pt
        HStack(spacing: 4) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)
            Text("Fanito")
                .font(.system(size: 13, weight: .semibold))
                .fixedSize()
            Spacer(minLength: 12)
            versionButton
        }
        .padding(.top, 14)
    }

    private var versionButton: some View {
        Button {
            dismiss()
            updates.checkForUpdates()
        } label: {
            HStack(spacing: 3) {
                if let available = updates.availableVersion {
                    Text(FanitoLocalization.format("New version %@", available))
                        .foregroundStyle(FanitoPalette.green)
                } else {
                    Text("v\(Self.version)")
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(FanitoPalette.foregroundTertiary)
            }
            .font(.system(size: 12))
            .lineLimit(1)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        // Sparkle 正在检查或正显示更新窗口时点了也不会响应，先置灰
        .disabled(!updates.canCheckForUpdates)
        .opacity(updates.canCheckForUpdates ? 1 : 0.5)
        .fanitoHoverHighlight(in: Capsule(), isEnabled: updates.canCheckForUpdates, outset: 4)
        .fanitoPointingHand(updates.canCheckForUpdates)
        .help(FanitoLocalization.string(updates.availableVersion == nil ? "Check for Updates…" : "Install the new version"))
    }

    private static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }
}

/// 面板分区之间的细线
struct PanelDivider: View {
    var body: some View {
        Rectangle()
            .fill(FanitoPalette.line)
            .frame(height: 0.5)
            .padding(.vertical, 12)
    }
}

/// 底栏：开机运行时间 + 设置、退出
struct PanelFooter: View {
    let visibility: PanelVisibilityState
    var onOpenSettings: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 8) {
            UptimeLabel(visibility: visibility)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                footerButton("gearshape", title: "Settings", shortcut: "⌘,") {
                    dismiss()
                    onOpenSettings()
                }
                .keyboardShortcut(",", modifiers: .command)
                footerButton("power", title: "Quit", shortcut: "⌘Q") {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(.top, 10)
        .padding(.bottom, 12)
    }

    private func footerButton(
        _ symbol: String,
        title: String,
        shortcut: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(FanitoPressButtonStyle(scale: 0.94))
        .fanitoFrostedButton(in: Circle())
        .help("\(FanitoLocalization.string(title)) \(shortcut)")
        .accessibilityLabel(FanitoLocalization.string(title))
    }
}

/// 开机运行时间：「已运行 X 天 X 小时 X 分钟 X 秒」，每秒走一次；不满一天不写天，不满一小时不写小时。
/// 数字加粗、大一号（12pt，其余 11pt）、用主色，其余用次要色；面板关着时停走
private struct UptimeLabel: View {
    @ObservedObject var visibility: PanelVisibilityState

    var body: some View {
        Group {
            if visibility.isPanelVisible {
                TimelineView(.periodic(from: .now, by: 1)) { _ in uptime }
            } else {
                uptime
            }
        }
        .help(FanitoLocalization.string("Time since this Mac last started."))
    }

    private var uptime: some View {
        Text(Self.text(uptime: ProcessInfo.processInfo.systemUptime))
            .lineLimit(1)
    }

    private static func text(uptime: TimeInterval) -> AttributedString {
        let total = Int(max(0, uptime))
        let days = total / 86_400, hours = total % 86_400 / 3_600, minutes = total % 3_600 / 60, seconds = total % 60
        var parts: [(Int, String)] = []
        if days > 0 { parts.append((days, "d")) }
        if days > 0 || hours > 0 { parts.append((hours, "h")) }
        parts += [(minutes, "min"), (seconds, "s")]

        var result = label(FanitoLocalization.string("Up"))
        for (value, unit) in parts {
            var number = AttributedString(" \(value)")
            number.font = .system(size: 12, weight: .bold).monospacedDigit()
            number.foregroundColor = FanitoPalette.foreground
            result += number + label(" " + FanitoLocalization.string(unit))
        }
        return result
    }

    private static func label(_ string: String) -> AttributedString {
        var text = AttributedString(string)
        text.font = .system(size: 11)
        text.foregroundColor = FanitoPalette.foregroundSecondary
        return text
    }
}
