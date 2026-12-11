import SwiftUI

private enum PanelSizing {
    static let width: CGFloat = 400
    static let horizontalPadding: CGFloat = 16
    /// 面板上下留给屏幕边缘的空隙
    static let screenMargin: CGFloat = 12
}

struct ContentView: View {
    var visibility: PanelVisibilityState = PanelVisibilityState()
    var onOpenSettings: () -> Void = {}
    @State private var headerHeight: CGFloat = 0
    @State private var footerHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 560
    @AppStorage(PreferenceKey.appearance) private var appearance = AppAppearance.system.rawValue
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                PanelHeader()
                PanelDivider()
            }
            .padding(.horizontal, PanelSizing.horizontalPadding)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    FanControlSection()
                    PanelDivider()
                    TemperatureSection()
                    PanelDivider()
                    SystemSection()
                }
                .padding(.horizontal, PanelSizing.horizontalPadding)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: scrollHeight)

            PanelFooter(visibility: visibility, onOpenSettings: onOpenSettings)
                .padding(.horizontal, PanelSizing.horizontalPadding)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { footerHeight = $0 }
        }
        .frame(width: PanelSizing.width)
        .background(FanitoPalette.panelDimming.ignoresSafeArea())
        .foregroundStyle(FanitoPalette.foreground)
        .tint(FanitoPalette.green)
        .preferredColorScheme(preferredColorScheme)
        .environment(\.locale, selectedLanguage.locale)
    }

    /// 内容不超过屏幕可用高度就按内容高度，超过就滚动
    private var scrollHeight: CGFloat {
        let screenLimit = (NSScreen.main?.visibleFrame.height ?? 900) - PanelSizing.screenMargin * 2
        let limit = max(200, screenLimit - headerHeight - footerHeight)
        return min(max(contentHeight, 1), limit)
    }

    private var selectedLanguage: AppLanguage {
        AppLanguage(rawValue: appLanguage) ?? .english
    }

    private var preferredColorScheme: ColorScheme? {
        switch AppAppearance(rawValue: appearance) ?? .system {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

#Preview {
    ContentView()
        .environmentObject(SystemMonitor())
        .environmentObject(FanController())
        .environmentObject(UpdateController())
}
