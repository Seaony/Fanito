import AppKit
import ServiceManagement
import SwiftUI

struct GeneralSettings: View {
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue
    @AppStorage(PreferenceKey.appearance) private var appearance = AppAppearance.system.rawValue
    @AppStorage(PreferenceKey.samplingInterval) private var samplingInterval = 0.7
    @AppStorage(PreferenceKey.showDockIcon) private var showDockIcon = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

    var body: some View {
        FanitoSettingsForm {
            FanServiceSettingsSection()

            FanitoFormSection(title: FanitoLocalization.string("Appearance and language")) {
                FanitoSideRow(FanitoLocalization.string("Appearance")) {
                    FanitoMenuPicker(
                        title: FanitoLocalization.string("Appearance"),
                        selection: Binding(
                            get: { AppAppearance(rawValue: appearance) ?? .system },
                            set: { appearance = $0.rawValue }
                        ),
                        options: AppAppearance.allCases.map { ($0, appearanceTitle($0)) }
                    )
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
            } footer: {
                Text(FanitoLocalization.string("Shorter intervals give smoother graphs and use slightly more CPU."))
            }

            FanitoFormSection(title: FanitoLocalization.string("Behavior")) {
                Toggle(
                    FanitoLocalization.string("Launch at login"),
                    isOn: Binding(get: { launchAtLogin }, set: updateLoginItem)
                )
                Toggle(FanitoLocalization.string("Show Dock icon"), isOn: $showDockIcon)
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
