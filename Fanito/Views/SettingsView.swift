import AppKit
import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case fans, display, alerts, general, about

    var id: String { rawValue }

    var title: String {
        let key: String = switch self {
        case .fans: "Fans"
        case .display: "Display"
        case .alerts: "Alerts"
        case .general: "General"
        case .about: "About"
        }
        return FanitoLocalization.string(key)
    }

    /// 风扇用资源里的实心四叶风扇（和菜单栏同一个形状），其余用系统符号
    var icon: Image {
        switch self {
        case .fans: Image("FanBlades")
        case .display: Image(systemName: "macwindow")
        case .alerts: Image(systemName: "bell")
        case .general: Image(systemName: "gearshape")
        case .about: Image(systemName: "info.circle")
        }
    }
}

struct SettingsView: View {
    let onLiveDataChange: (Bool) -> Void
    @State private var section: SettingsSection = .fans
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue

    var body: some View {
        TabView(selection: $section) {
            ForEach(SettingsSection.allCases) { item in
                FanitoSettingsScrollablePage {
                    Group {
                        switch item {
                        case .fans: FanSettings()
                        case .display: DisplaySettings()
                        case .alerts: AlertSettings()
                        case .general: GeneralSettings()
                        case .about: AboutSettings()
                        }
                    }
                }
                .tabItem { Label { Text(item.title) } icon: { item.icon } }
                .tag(item)
            }
        }
        .onChange(of: section, initial: true) { _, section in
            onLiveDataChange(section != .general && section != .about)
        }
        .id(appLanguage)
        .frame(width: 640)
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
