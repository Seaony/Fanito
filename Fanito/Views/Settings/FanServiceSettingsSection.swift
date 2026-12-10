import AppKit
import SwiftUI

/// 风扇页顶部的控制服务提示：服务没装好时显示，铺一层底色、不加描边，不能关，报错也显示在这里。
struct FanServiceNotice: View {
    @EnvironmentObject private var fanController: FanController
    @State private var confirmingUninstall = false
    /// 安装这类没有状态变化可看的操作，点下后短暂显示进行中。
    @State private var busy = false

    private var isError: Bool {
        if case .unavailable = fanController.serviceState { return true }
        return false
    }

    var body: some View {
        let tint = isError ? FanitoSettingsTheme.error.opacity(0.1) : FanitoSettingsTheme.primaryText.opacity(0.06)
        VStack(alignment: .leading, spacing: FanitoSettingsSpace.md) {
            HStack(spacing: FanitoSettingsSpace.md) {
                icon
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FanitoSettingsTheme.primaryText)
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(isError ? FanitoSettingsTheme.error : FanitoSettingsTheme.secondaryText)
                        .fanitoCopyMenu(detail, isEnabled: isError)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: FanitoSettingsSpace.md)
                if busy { ProgressView().controlSize(.small) } else { action }
            }
            if let error = fanController.lastError {
                FanControlErrorRow(message: error)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, FanitoSettingsSpace.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onChange(of: fanController.serviceState) { busy = false }
        .onChange(of: fanController.lastError) { busy = false }
        .fanitoUninstallConfirmation(isPresented: $confirmingUninstall) {
            startBusy()
            fanController.uninstallService()
        }
    }

    private var title: String {
        switch fanController.serviceState {
        case .checking: FanitoLocalization.string("Checking the control service…")
        case .notInstalled: FanitoLocalization.string("Control service not installed")
        case .requiresApproval: FanitoLocalization.string("Allow the control service in System Settings")
        case .unavailable: FanitoLocalization.string("Control service unavailable")
        case .ready: FanitoLocalization.string("Control service installed")
        }
    }

    private var detail: String {
        switch fanController.serviceState {
        case .checking: FanitoLocalization.string("This only takes a moment.")
        case .notInstalled: FanitoLocalization.string("Install it so Fanito can set fan speeds.")
        case .requiresApproval:
            FanitoLocalization.string("Turn on Fanito under Login Items in System Settings, then come back.")
        case .unavailable(let reason): reason
        case .ready: ""
        }
    }

    private var icon: some View {
        let symbol: String
        let color: Color
        switch fanController.serviceState {
        case .requiresApproval: (symbol, color) = ("exclamationmark.shield", FanitoSettingsTheme.primaryText)
        case .unavailable: (symbol, color) = ("xmark.shield", FanitoSettingsTheme.error)
        default: (symbol, color) = ("shield", FanitoSettingsTheme.primaryText)
        }
        return ZStack {
            Circle().fill(color.opacity(isError ? 0.12 : 0.08))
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
        case .checking, .ready:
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
            .fixedSize()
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
}

/// 风扇页顶部的「控制服务」：服务装好后显示，一行状态加卸载，下面跟着报错。
struct FanServiceSettingsSection: View {
    @EnvironmentObject private var fanController: FanController
    @State private var confirmingUninstall = false
    @State private var busy = false

    var body: some View {
        FanitoFormSection(title: FanitoLocalization.string("Control service")) {
            HStack(spacing: FanitoSettingsSpace.md) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 15))
                    .foregroundStyle(FanitoSettingsTheme.accent)
                    .accessibilityHidden(true)
                if fanController.fans.isEmpty {
                    FanitoSettingsRowLabel(
                        title: FanitoLocalization.string("Installed"),
                        detail: FanitoLocalization.string("No fans were detected on this Mac.")
                    )
                } else {
                    Text(FanitoLocalization.format("Installed · %d fans detected", fanController.fans.count))
                }
                Spacer(minLength: FanitoSettingsSpace.md)
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Button(FanitoLocalization.string("Uninstall…")) { confirmingUninstall = true }
                        .buttonStyle(FanitoFlatButtonStyle())
                }
            }
            .font(.system(size: 13))
            if let error = fanController.lastError {
                FanControlErrorRow(message: error)
            }
        }
        .onChange(of: fanController.serviceState) { busy = false }
        .onChange(of: fanController.lastError) { busy = false }
        .fanitoUninstallConfirmation(isPresented: $confirmingUninstall) {
            busy = true
            fanController.uninstallService()
            Task {
                try? await Task.sleep(for: .seconds(2))
                busy = false
            }
        }
    }
}

/// 下发、安装失败的原因（含错误码），右键可拷贝、可关闭。
struct FanControlErrorRow: View {
    let message: String
    @EnvironmentObject private var fanController: FanController

    var body: some View {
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

private extension View {
    func fanitoUninstallConfirmation(isPresented: Binding<Bool>, perform: @escaping () -> Void) -> some View {
        confirmationDialog(
            FanitoLocalization.string("Uninstall the control service?"),
            isPresented: isPresented,
            titleVisibility: .visible
        ) {
            Button(FanitoLocalization.string("Uninstall"), role: .destructive, action: perform)
            Button(FanitoLocalization.string("Cancel"), role: .cancel) {}
        } message: {
            Text(FanitoLocalization.string(
                "Fans go back to macOS, and Fanito can't set their speed until you install the service again."
            ))
        }
    }
}
