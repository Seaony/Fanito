import SwiftUI

/// 「预设」小节：每行 4 格等宽，预设小卡在前；还能新建时末尾放一个同样宽的「+」。
struct FanPresetSection: View {
    @Binding var editingID: CoolingPresetID
    let actions: FanPresetActions
    @EnvironmentObject private var fanController: FanController

    private static let columns = 4
    private static let spacing: CGFloat = 6

    /// 一格：预设小卡或「+」。
    private enum Cell {
        case preset(FanPreset)
        case new
    }

    private var canCreate: Bool {
        fanController.presets.filter { !$0.isBuiltIn }.count < CustomPresetRules.maximumCount
    }

    /// 每行 4 格，超出才换行（1.2.0 时建的多个自定义预设）。
    private var rows: [[Cell]] {
        let all = fanController.presets.map(Cell.preset) + (canCreate ? [Cell.new] : [])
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

    /// 只有「+」的格子，宽高和小卡一致。
    private var newButton: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return Button {
            if let id = fanController.createPreset() { editingID = id }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    shape.strokeBorder(
                        FanitoSettingsTheme.primaryText.opacity(0.22),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                }
                .fanitoHoverHighlight(in: shape)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .fanitoPointingHand()
        .help(FanitoLocalization.string("New preset"))
        .accessibilityLabel(FanitoLocalization.string("New preset"))
    }

    var body: some View {
        VStack(spacing: Self.spacing) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: Self.spacing) {
                    ForEach(0..<Self.columns, id: \.self) { column in
                        if column < row.count {
                            switch row[column] {
                            case .preset(let preset): tile(preset)
                            case .new: newButton
                            }
                        } else {
                            Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// 一张预设小卡：名字、运行标记，第二行是曲线概况。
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
                // 名字放不下时折成两行（如英文 Strong Cooling），标记对齐第一行
                HStack(alignment: .top, spacing: 6) {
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
        .accessibilityValue(preset.isRunning ? FanitoLocalization.string("Running") : "")
    }
}

/// 小卡上运行中的绿点和第二行的曲线概况文字。
struct FanPresetMarks: View {
    let preset: FanPreset

    var body: some View {
        if preset.isRunning {
            Circle().fill(FanitoSettingsTheme.accent).frame(width: 6, height: 6)
                .help(FanitoLocalization.string("Running"))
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
