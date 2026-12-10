import AppKit
import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue
    @AppStorage(PreferenceKey.appearance) private var appearance = AppAppearance.system.rawValue
    @AppStorage(PreferenceKey.samplingInterval) private var samplingInterval = 0.7
    @AppStorage(PreferenceKey.windowZoom) private var windowZoom = 1.0
    @AppStorage(PreferenceKey.showDockIcon) private var showDockIcon = false
    @AppStorage(PreferenceKey.compactMenuBar) private var compactMenuBar = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?
    @State private var pendingWindowZoom: Double?

    var body: some View {
        FanitoSettingsForm {
            FanitoFormSection(title: FanitoLocalization.string("Appearance and language")) {
                FanitoSideRow(FanitoLocalization.string("Appearance")) {
                    FanitoChoiceButtons(
                        options: AppAppearance.allCases,
                        selection: Binding(
                            get: { AppAppearance(rawValue: appearance) ?? .system },
                            set: { appearance = $0.rawValue }
                        ),
                        title: appearanceTitle,
                        symbol: appearanceSymbol,
                        iconOnly: true
                    )
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(FanitoLocalization.string("Appearance"))
                }
                FanitoSideRow(FanitoLocalization.string("Language")) {
                    FanitoMenuPicker(
                        title: FanitoLocalization.string("Language"),
                        selection: Binding(
                            get: { AppLanguage(rawValue: appLanguage) ?? .english },
                            set: {
                                appLanguage = $0.rawValue
                                FanitoLocalization.setLanguage($0)
                            }
                        ),
                        options: [(.english, "English"), (.simplifiedChinese, "简体中文")]
                    )
                }
            }

            FanitoFormSection(title: FanitoLocalization.string("Sampling and display")) {
                FanitoSideRow(FanitoLocalization.string("Sampling interval")) {
                    FanitoMenuPicker(
                        title: FanitoLocalization.string("Sampling interval"),
                        selection: $samplingInterval,
                        options: [0.3, 0.7, 1.0, 2.0, 5.0].map { interval in
                            let value = interval.rounded() == interval
                                ? String(Int(interval)) : String(format: "%.1f", interval)
                            return (interval, FanitoLocalization.format("%@ s", value))
                        }
                    )
                }
                FanitoSideRow(FanitoLocalization.string("Window zoom")) {
                    HStack(spacing: 8) {
                        Text("0.5×")
                            .font(.system(size: 12))
                            .foregroundStyle(FanitoSettingsTheme.secondaryText)
                        Slider(
                            value: Binding(
                                get: { pendingWindowZoom ?? windowZoom },
                                set: { pendingWindowZoom = $0 }
                            ),
                            in: 0.5...1.5,
                            step: 0.1,
                            onEditingChanged: { isEditing in
                                guard !isEditing, let pendingWindowZoom else { return }
                                windowZoom = pendingWindowZoom
                                self.pendingWindowZoom = nil
                            }
                        )
                        .accessibilityLabel(FanitoLocalization.string("Window zoom"))
                        .frame(width: 110)
                        Text(String(format: "%.1f×", pendingWindowZoom ?? windowZoom))
                            .font(.system(size: 13))
                            .monospacedDigit()
                            .frame(width: 34, alignment: .trailing)
                        Button(FanitoLocalization.string("Reset")) {
                            pendingWindowZoom = nil
                            windowZoom = 1.0
                        }
                        .buttonStyle(FanitoFlatButtonStyle())
                        .fixedSize()
                        .disabled((pendingWindowZoom ?? windowZoom) == 1.0)
                    }
                    .fixedSize()
                }
            } footer: {
                Text(FanitoLocalization.string("Shorter intervals give smoother graphs and use slightly more CPU."))
                Text(FanitoLocalization.string("Zoom applies to the menu bar panel."))
            }

            FanitoFormSection(title: FanitoLocalization.string("Behavior")) {
                Toggle(
                    FanitoLocalization.string("Launch at login"),
                    isOn: Binding(get: { launchAtLogin }, set: updateLoginItem)
                )
                Toggle(FanitoLocalization.string("Show Dock icon"), isOn: $showDockIcon)
                Toggle(isOn: $compactMenuBar) {
                    FanitoSettingsRowLabel(
                        title: FanitoLocalization.string("Compact menu bar"),
                        detail: FanitoLocalization.string("Show only the first selected item")
                    )
                }
            } footer: {
                if let loginItemError {
                    Text(loginItemError).foregroundStyle(FanitoSettingsTheme.error)
                }
            }
        }
    }

    private func appearanceTitle(_ appearance: AppAppearance) -> String {
        FanitoLocalization.string(appearance == .system ? "Follow system" : appearance.rawValue.capitalized)
    }

    private func appearanceSymbol(_ appearance: AppAppearance) -> String? {
        switch appearance {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }

    private func updateLoginItem(_ isEnabled: Bool) {
        do {
            if isEnabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = isEnabled
            loginItemError = nil
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            loginItemError = error.localizedDescription
        }
    }

}
