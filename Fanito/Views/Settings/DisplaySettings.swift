import SwiftUI

/// 「显示」页：菜单栏显示什么（风扇图标加转速、功耗或温度三选一），面板里放哪些系统区块。
struct DisplaySettings: View {
    @EnvironmentObject private var monitor: SystemMonitor
    @Environment(\.locale) private var locale
    @AppStorage(PreferenceKey.menuBarValue) private var shownValue = MenuBarValue.fanSpeed.rawValue
    @AppStorage(PreferenceKey.menuBarStyle) private var style = MenuBarDisplayStyle.iconValue.rawValue
    @AppStorage(PreferenceKey.menuBarFanValue) private var fanValue = MenuBarFanValue.fastest.rawValue
    @AppStorage(PreferenceKey.panelBlockOrder) private var storedOrder = ""
    @AppStorage(PreferenceKey.showCPU) private var showCPU = true
    @AppStorage(PreferenceKey.showMemory) private var showMemory = true
    @AppStorage(PreferenceKey.showGPU) private var showGPU = true
    @AppStorage(PreferenceKey.showNetwork) private var showNetwork = true
    @AppStorage(PreferenceKey.showStorage) private var showStorage = true
    @AppStorage(PreferenceKey.showPower) private var showPower = true

    private var shown: MenuBarValue { MenuBarValue(rawValue: shownValue) ?? .fanSpeed }
    private var currentStyle: MenuBarDisplayStyle { MenuBarDisplayStyle(rawValue: style) ?? .iconValue }
    private var currentFanValue: MenuBarFanValue { MenuBarFanValue(rawValue: fanValue) ?? .fastest }

    var body: some View {
        FanitoSettingsForm {
            FanitoFormSection(title: localized("Menu bar")) {
                MenuBarPreview(item: item(currentStyle), locale: locale)
                FanitoSideRow(localized("Show")) {
                    FanitoMenuPicker(
                        title: localized("Show"),
                        selection: Binding(get: { shown }, set: { shownValue = $0.rawValue }),
                        options: MenuBarValue.allCases.map { ($0, $0.title(language: language)) }
                    )
                }
                if shown == .fanSpeed {
                    FanitoSideRow(localized("With several fans")) {
                        FanitoMenuPicker(
                            title: localized("With several fans"),
                            selection: Binding(get: { currentFanValue }, set: { fanValue = $0.rawValue }),
                            options: MenuBarFanValue.allCases.map { ($0, $0.title(language: language)) }
                        )
                    }
                    .transition(FanitoMotion.disclosureTransition)
                }
                VStack(alignment: .leading, spacing: 10) {
                    Text(localized("Display style"))
                        .font(.system(size: 13))
                    HStack(spacing: FanitoSettingsSpace.sm) {
                        ForEach(MenuBarDisplayStyle.allCases, id: \.self, content: styleTile)
                    }
                }
                .padding(.bottom, 6)
            } footer: {
                Text(localized("The fan icon spins with the real fan speed and stays still when the fans stop."))
            }
            .fanitoAnimation(FanitoMotion.disclosure, value: shown)

            VStack(alignment: .leading, spacing: FanitoSettingsSpace.sm) {
                FanSectionHeader(title: localized("Panel blocks")) {
                    Text(String(format: localized("Showing %d of %d"), visibleCount, SystemBlockID.allCases.count))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                }
                blockGrid
                Text(localized("Same order as the panel. Drag blocks in the panel to rearrange them."))
                    .font(.system(size: 12))
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, FanitoSettingsSpace.xs)
            }
        }
    }

    // MARK: - 菜单栏

    private func item(_ style: MenuBarDisplayStyle) -> MenuBarStrip.Item {
        MenuBarStrip.Item(shown, style: style, fanValue: currentFanValue, monitor: monitor, language: language)
    }

    /// 显示方式：每种一张带预览的小卡，选中的描深边
    private func styleTile(_ option: MenuBarDisplayStyle) -> some View {
        let isSelected = option == currentStyle
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            style = option.rawValue
        } label: {
            VStack(spacing: FanitoSettingsSpace.sm) {
                MenuBarStrip(item: item(option), playsFan: false)
                    .frame(maxWidth: .infinity, minHeight: 26)
                    .background(
                        FanitoSettingsTheme.primaryText.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                    )
                Text(option.title(language: language))
                    .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? FanitoSettingsTheme.primaryText : FanitoSettingsTheme.secondaryText)
            }
            .padding(.horizontal, FanitoSettingsSpace.sm)
            .padding(.top, 10)
            .padding(.bottom, FanitoSettingsSpace.sm)
            .frame(maxWidth: .infinity)
            .background(FanitoSettingsTheme.background, in: shape)
            .overlay {
                shape.strokeBorder(
                    isSelected ? FanitoSettingsTheme.primaryText.opacity(0.55) : FanitoSettingsTheme.border,
                    lineWidth: isSelected ? 1.5 : 0.5
                )
            }
            .fanitoHoverHighlight(in: shape, onTop: true)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .fanitoPointingHand()
        .accessibilityLabel(option.title(language: language))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - 面板区块

    private var visibleCount: Int {
        [showCPU, showMemory, showGPU, showNetwork, showStorage, showPower].filter { $0 }.count
    }

    /// 两列，顺序和面板里拖好的一致
    private var blockGrid: some View {
        let order = SystemBlockOrder.decode(storedOrder)
        let rows = stride(from: 0, to: order.count, by: 2).map { Array(order[$0..<min($0 + 2, order.count)]) }
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { FanitoSeparator() }
                HStack(spacing: 0) {
                    blockCell(row[0])
                    Rectangle().fill(FanitoSettingsTheme.border).frame(width: 0.5)
                    if row.count > 1 { blockCell(row[1]) } else { Color.clear.frame(maxWidth: .infinity) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .fanitoCard(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func blockCell(_ id: SystemBlockID) -> some View {
        let isOn = binding(for: id)
        let color = isOn.wrappedValue ? FanitoSettingsTheme.primaryText : FanitoSettingsTheme.primaryText.opacity(0.42)
        return Toggle(isOn: isOn) {
            HStack(spacing: FanitoSettingsSpace.sm) {
                Image(systemName: id.symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(isOn.wrappedValue ? FanitoSettingsTheme.secondaryText : color)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(blockTitle(id))
                    .foregroundStyle(color)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
    }

    private func blockTitle(_ id: SystemBlockID) -> String {
        let key: String = switch id {
        case .cpu: "CPU"
        case .memory: "Memory"
        case .gpu: "GPU"
        case .network: "Network"
        case .storage: "Storage"
        case .power: "Power"
        }
        return localized(key)
    }

    private func binding(for id: SystemBlockID) -> Binding<Bool> {
        switch id {
        case .cpu: $showCPU
        case .memory: $showMemory
        case .gpu: $showGPU
        case .network: $showNetwork
        case .storage: $showStorage
        case .power: $showPower
        }
    }

    // MARK: - 语言

    private var language: AppLanguage { AppLanguage(rawValue: locale.identifier) ?? .english }

    private func localized(_ key: String) -> String {
        FanitoLocalization.string(key, language: language)
    }
}

/// 菜单栏预览：一条模拟菜单栏，右边是 Fanito 这一项加几个系统图标和时间
private struct MenuBarPreview: View {
    let item: MenuBarStrip.Item
    let locale: Locale

    var body: some View {
        HStack(spacing: 14) {
            Spacer(minLength: 0)
            MenuBarStrip(item: item)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .overlay {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(FanitoSettingsTheme.primaryText.opacity(0.2), lineWidth: 1)
                }
            Group {
                Image(systemName: "wifi")
                Image(systemName: "battery.100")
                Image(systemName: "magnifyingglass")
            }
            .font(.system(size: 13))
            .accessibilityHidden(true)
            // 时间每分钟自己刷新，不靠读数变化带着重画
            TimelineView(.everyMinute) { context in
                Text(context.date.formatted(.dateTime.month().day().weekday(.abbreviated).hour().minute().locale(locale)))
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
            }
        }
        .foregroundStyle(FanitoSettingsTheme.primaryText)
        .padding(.horizontal, FanitoSettingsSpace.md)
        .frame(height: 30)
        .background(
            FanitoSettingsTheme.primaryText.opacity(0.05),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .padding(.vertical, 6)
    }
}
