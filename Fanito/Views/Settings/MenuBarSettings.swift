import SwiftUI

/// 菜单栏只显示一项：风扇图标加转速、功耗或温度三选一
struct MenuBarSettings: View {
    @EnvironmentObject private var monitor: SystemMonitor
    @Environment(\.locale) private var locale
    @AppStorage(PreferenceKey.menuBarValue) private var shownValue = MenuBarValue.fanSpeed.rawValue
    @AppStorage(PreferenceKey.menuBarStyle) private var style = MenuBarDisplayStyle.iconValue.rawValue
    @AppStorage(PreferenceKey.menuBarFanValue) private var fanValue = MenuBarFanValue.fastest.rawValue

    var body: some View {
        let shown = MenuBarValue(rawValue: shownValue) ?? .fanSpeed
        let item = MenuBarStrip.Item(
            shown,
            style: MenuBarDisplayStyle(rawValue: style) ?? .iconValue,
            fanValue: MenuBarFanValue(rawValue: fanValue) ?? .fastest,
            monitor: monitor,
            language: language
        )

        FanitoSettingsForm {
            FanitoFormSection(title: localized("Preview")) {
                HStack(spacing: 14) {
                    MenuBarStrip(item: item)
                    Text(Date.now.formatted(.dateTime.weekday(.abbreviated).hour().minute().locale(locale)))
                        .font(.system(size: 12))
                        .foregroundStyle(FanitoSettingsTheme.secondaryText)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.vertical, 7)
            }

            FanitoFormSection(title: localized("Items in menu bar")) {
                FanitoSideRow(localized("Show")) {
                    FanitoMenuPicker(
                        title: localized("Show"),
                        selection: Binding(get: { shown }, set: { shownValue = $0.rawValue }),
                        options: MenuBarValue.allCases.map { ($0, $0.title(language: language)) }
                    )
                }
                FanitoSideRow(localized("Display style")) {
                    FanitoMenuPicker(
                        title: localized("Display style"),
                        selection: Binding(get: { item.style }, set: { style = $0.rawValue }),
                        options: MenuBarDisplayStyle.allCases.map { ($0, $0.title(language: language)) }
                    )
                }
                if shown == .fanSpeed {
                    FanitoSideRow(localized("Value")) {
                        FanitoMenuPicker(
                            title: localized("Value"),
                            selection: Binding(
                                get: { MenuBarFanValue(rawValue: fanValue) ?? .fastest },
                                set: { fanValue = $0.rawValue }
                            ),
                            options: MenuBarFanValue.allCases.map { ($0, $0.title(language: language)) }
                        )
                    }
                    .transition(FanitoMotion.disclosureTransition)
                }
            } footer: {
                Text(localized("The fan icon spins with the real fan speed and stays still when the fans stop."))
            }
            .fanitoAnimation(FanitoMotion.disclosure, value: shown)
        }
    }

    private var language: AppLanguage { AppLanguage(rawValue: locale.identifier) ?? .english }

    private func localized(_ key: String) -> String {
        FanitoLocalization.string(key, language: language)
    }
}
