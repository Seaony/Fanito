import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, fans, menuBar, modules, alerts, about

    var id: String { rawValue }

    var title: String {
        let key: String = switch self {
        case .general: "General"
        case .fans: "Fans"
        case .menuBar: "Menu Bar"
        case .modules: "Modules"
        case .alerts: "Alerts"
        case .about: "About"
        }
        return FanitoLocalization.string(key)
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .fans: "fan"
        case .menuBar: "menubar.rectangle"
        case .modules: "square.grid.2x2"
        case .alerts: "bell"
        case .about: "info.circle"
        }
    }
}

struct SettingsView: View {
    @State private var section: SettingsSection = .general
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue

    var body: some View {
        TabView(selection: $section) {
            ForEach(SettingsSection.allCases) { item in
                FanitoSettingsScrollablePage {
                    Group {
                        switch item {
                        case .general: GeneralSettings()
                        case .fans: FanSettings()
                        case .menuBar: MenuBarSettings()
                        case .modules: ModuleSettings()
                        case .alerts: AlertSettings()
                        case .about: AboutSettings()
                        }
                    }
                }
                .tabItem { Label(item.title, systemImage: item.symbol) }
                .tag(item)
            }
        }
        .id(appLanguage)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .background(FanitoSettingsTheme.background)
        .buttonStyle(FanitoFlatButtonStyle())
        .toggleStyle(FanitoFormSwitchStyle())
        .controlSize(.small)
        .tint(FanitoSettingsTheme.accent)
        .foregroundStyle(FanitoSettingsTheme.primaryText)
        .environment(\.locale, (AppLanguage(rawValue: appLanguage) ?? .english).locale)
    }
}

// 短页随内容收缩，长页限高滚动，不让内容进入工具栏。
struct FanitoSettingsScrollablePage<Content: View>: View {
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 640

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(height: min(640, contentHeight))
        .clipped()
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .fanitoSettingsPageTop()
        .background(FanitoSettingsTheme.background)
    }
}
