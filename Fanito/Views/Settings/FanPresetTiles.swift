import SwiftUI

/// 「预设」小节：每行 4 张文字小卡，末尾是「+」小方块。
struct FanPresetSection: View {
    @Binding var editingID: CoolingPresetID
    let actions: FanPresetActions
    @EnvironmentObject private var fanController: FanController

    private static let columns = 4
    private static let newButtonWidth: CGFloat = 32
    private static let spacing: CGFloat = 6

    /// 每行 4 张预设，超出才换行。
    private var rows: [[FanPreset]] {
        let all = fanController.presets
        return stride(from: 0, to: all.count, by: Self.columns).map {
            Array(all[$0..<min($0 + Self.columns, all.count)])
        }
    }

    private func tile(_ preset: FanPreset) -> some View {
        FanPresetTile(preset: preset, isEditing: preset.id == editingID) {
            editingID = preset.id
        }
        .contextMenu {
            if !preset.isBuiltIn {
                Button(FanitoLocalization.string("Rename…")) { actions.rename(preset) }
                Button(FanitoLocalization.string("Delete…"), role: .destructive) { actions.delete(preset) }
            }
        }
    }

    /// 只有「+」的小方块，高度和卡片一致。
    private var newButton: some View {
        let full = customCount >= CustomPresetRules.maximumCount
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            if let id = fanController.createPreset() { editingID = id }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
                .frame(width: Self.newButtonWidth)
                .frame(maxHeight: .infinity)
                .overlay {
                    shape.strokeBorder(
                        FanitoSettingsTheme.primaryText.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                }
                .fanitoHoverHighlight(in: shape, isEnabled: !full)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .fanitoPointingHand(!full)
        .disabled(full)
        .help(
            full
                ? FanitoLocalization.format("You can create up to %d custom presets", CustomPresetRules.maximumCount)
                : FanitoLocalization.string("New preset")
        )
        .accessibilityLabel(FanitoLocalization.string("New preset"))
    }

    private var customCount: Int { fanController.presets.filter { !$0.isBuiltIn }.count }

    var body: some View {
        VStack(spacing: Self.spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                let isLast = rowIndex == rows.count - 1
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(0..<Self.columns, id: \.self) { column in
                        if column < row.count {
                            tile(row[column])
                        } else if isLast && column == row.count {
                            newButton.frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                    // 满 4 张时「新建」放在这一行末尾的小方格里
                    if isLast && row.count == Self.columns {
                        newButton
                    } else {
                        Color.clear.frame(width: Self.newButtonWidth, height: 1)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 一张预设小卡：图标、名字、运行 / 已放进面板标记，第二行是曲线概况。
private struct FanPresetTile: View {
    let preset: FanPreset
    let isEditing: Bool
    let action: () -> Void

    /// 13pt 名字一行的高度
    private static let firstLineHeight: CGFloat = 16

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                // 名字放不下时折成两行（如英文 Strong Cooling），图标和标记对齐第一行
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: preset.systemImage)
                        .font(.system(size: 12))
                        .foregroundStyle(isEditing ? FanitoSettingsTheme.primaryText : FanitoSettingsTheme.secondaryText)
                        .frame(height: Self.firstLineHeight)
                    Text(preset.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(FanitoSettingsTheme.primaryText)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    FanPresetMarks(preset: preset)
                        .frame(height: Self.firstLineHeight)
                }
                Text(FanPresetMarks.summary(preset))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            // 同一排小卡一样高
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // 正在编辑：换成控件底色，不加描边
            .background(isEditing ? FanitoSettingsTheme.controlFill : FanitoSettingsTheme.surface, in: shape)
            .overlay {
                if !isEditing { shape.strokeBorder(FanitoSettingsTheme.border, lineWidth: 0.5) }
            }
            .fanitoHoverHighlight(in: shape, onTop: true)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .fanitoPointingHand()
        .accessibilityLabel(preset.title)
        .accessibilityAddTraits(isEditing ? .isSelected : [])
        .accessibilityValue(
            [preset.isRunning ? FanitoLocalization.string("Running") : nil,
             preset.isPinned ? FanitoLocalization.string("Shown in the panel") : nil]
                .compactMap { $0 }.joined(separator: ", ")
        )
    }
}

/// 运行中的绿点和放进面板的图钉，小卡和编辑卡标题共用。
struct FanPresetMarks: View {
    let preset: FanPreset

    var body: some View {
        HStack(spacing: 4) {
            if preset.isRunning {
                Circle().fill(FanitoSettingsTheme.accent).frame(width: 6, height: 6)
                    .help(FanitoLocalization.string("Running"))
            }
            if preset.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .help(FanitoLocalization.string("Shown in the panel"))
            }
        }
    }

    /// 「最高 85% · 40° 起转」
    static func summary(_ preset: FanPreset) -> String {
        FanitoLocalization.format(
            "Max %d%% · from %d°",
            Int(preset.curve.peakPercent.rounded()),
            Int((preset.curve.startCelsius ?? FanCurveProfile.minimumCelsius).rounded())
        )
    }
}
