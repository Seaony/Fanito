import AppKit
import SwiftUI

/// 「通用」页顶部的控制服务卡片：显示安装状态，并给出对应的下一步操作。
struct FanServiceSettingsSection: View {
    @EnvironmentObject private var fanController: FanController
    @State private var confirmingUninstall = false
    /// 卸载这类没有状态变化可看的操作，点下后短暂显示进行中。
    @State private var busy = false

    var body: some View {
        FanitoFormSection {
            HStack(spacing: FanitoSettingsSpace.md) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FanitoSettingsTheme.primaryText)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(FanitoSettingsTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: FanitoSettingsSpace.md)
                if busy { ProgressView().controlSize(.small) } else { action }
            }
            if let error = fanController.lastError {
                errorRow(error)
            }
        }
        .onChange(of: fanController.serviceState) { busy = false }
        .onChange(of: fanController.lastError) { busy = false }
        .task { fanController.refreshServiceStatus() }
        // 从系统设置回来时重新检查
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            fanController.refreshServiceStatus()
        }
        .confirmationDialog(
            FanitoLocalization.string("Uninstall the control service?"),
            isPresented: $confirmingUninstall,
            titleVisibility: .visible
        ) {
            Button(FanitoLocalization.string("Uninstall"), role: .destructive) {
                startBusy()
                fanController.uninstallService()
            }
            Button(FanitoLocalization.string("Cancel"), role: .cancel) {}
        } message: {
            Text(FanitoLocalization.string(
                "Fans go back to macOS, and Fanito can't set their speed until you install the service again."
            ))
        }
    }

    // MARK: - 各状态的内容

    private var title: String {
        switch fanController.serviceState {
        case .checking: FanitoLocalization.string("Checking the control service…")
        case .notInstalled: FanitoLocalization.string("Control service not installed")
        case .requiresApproval: FanitoLocalization.string("Allow the control service in System Settings")
        case .ready:
            fanController.fans.isEmpty
                ? FanitoLocalization.string("Control service installed")
                : FanitoLocalization.format("Control service installed · %d fans detected", fanController.fans.count)
        case .unavailable: FanitoLocalization.string("Control service unavailable")
        }
    }

    private var detail: String {
        switch fanController.serviceState {
        case .checking:
            FanitoLocalization.string("This only takes a moment.")
        case .notInstalled:
            FanitoLocalization.string("Install it so Fanito can set fan speeds.")
        case .requiresApproval:
            FanitoLocalization.string("Turn on Fanito under Login Items in System Settings, then come back.")
        case .ready:
            (fanController.fans.isEmpty ? FanitoLocalization.string("No fans were detected on this Mac. ") : "")
                + FanitoLocalization.string("When Fanito quits, the Mac sleeps or a write fails, fans go back to macOS immediately.")
        case .unavailable(let reason):
            reason
        }
    }

    private var icon: some View {
        let symbol: String
        let color: Color
        switch fanController.serviceState {
        case .checking: (symbol, color) = ("shield", FanitoSettingsTheme.secondaryText)
        case .notInstalled: (symbol, color) = ("shield", FanitoSettingsTheme.secondaryText)
        case .requiresApproval: (symbol, color) = ("exclamationmark.shield", FanitoSettingsTheme.primaryText)
        case .ready: (symbol, color) = ("checkmark.shield", FanitoSettingsTheme.accent)
        case .unavailable: (symbol, color) = ("xmark.shield", FanitoSettingsTheme.error)
        }
        return ZStack {
            Circle().fill(color.opacity(0.16))
            if fanController.serviceState == .checking {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(color)
            }
        }
        .frame(width: 32, height: 32)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var action: some View {
        switch fanController.serviceState {
        case .checking:
            EmptyView()
        case .notInstalled:
            Button(FanitoLocalization.string("Install")) {
                startBusy()
                fanController.installService()
            }
                .buttonStyle(FanitoFlatButtonStyle(prominent: true))
        case .requiresApproval:
            Button(FanitoLocalization.string("Open System Settings")) { fanController.openLoginItemsSettings() }
                .buttonStyle(FanitoFlatButtonStyle(prominent: true))
        case .ready:
            Button(FanitoLocalization.string("Uninstall…")) { confirmingUninstall = true }
                .buttonStyle(FanitoFlatButtonStyle())
        case .unavailable:
            HStack(spacing: FanitoSettingsSpace.sm) {
                Button(FanitoLocalization.string("Check Again")) { fanController.refreshServiceStatus() }
                    .buttonStyle(FanitoFlatButtonStyle())
                Button(FanitoLocalization.string("Uninstall…")) { confirmingUninstall = true }
                    .buttonStyle(FanitoFlatButtonStyle())
                Button(FanitoLocalization.string("Reinstall")) {
                    startBusy()
                    fanController.installService()
                }
                .buttonStyle(FanitoFlatButtonStyle(prominent: true))
            }
        }
    }

    private func startBusy() {
        busy = true
        // 状态和错误都没变化时也要收起进行中
        Task {
            try? await Task.sleep(for: .seconds(2))
            busy = false
        }
    }

    /// 安装、卸载失败的原因（含错误码），右键可拷贝、可关闭。
    private func errorRow(_ message: String) -> some View {
        HStack(alignment: .top, spacing: FanitoSettingsSpace.sm) {
            Text(message)
                .font(.system(size: 12))
                .foregroundStyle(FanitoSettingsTheme.error)
                .fanitoCopyMenu(message)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(action: { fanController.clearError() }) {
                Image(systemName: "xmark")
            }
            .buttonStyle(FanitoFlatButtonStyle(compact: true))
            .help(FanitoLocalization.string("Dismiss"))
            .accessibilityLabel(FanitoLocalization.string("Dismiss"))
        }
    }
}
