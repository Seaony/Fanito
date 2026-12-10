import SwiftUI

/// 「预设」小节：每行 3 张的小卡，末尾是「+」小方块。
struct FanPresetSection: View {
    @Binding var editingID: CoolingPresetID
    @EnvironmentObject private var fanController: FanController
    @State private var renaming: FanPreset?
    @State private var renameText = ""
    @State private var renameProblem: String?
    @State private var deleting: FanPreset?

    /// 每行 3 张预设，超出才换行。
    private var rows: [[FanPreset]] {
        let all = fanController.presets
        return stride(from: 0, to: all.count, by: 3).map { Array(all[$0..<min($0 + 3, all.count)]) }
    }

    private func tile(_ preset: FanPreset) -> some View {
        FanPresetTile(preset: preset, isEditing: preset.id == editingID) {
            editingID = preset.id
        }
        .contextMenu {
            if !preset.isBuiltIn {
                Button(FanitoLocalization.string("Rename…")) { beginRename(preset) }
                Button(FanitoLocalization.string("Delete…"), role: .destructive) { deleting = preset }
            }
        }
    }

    /// 只有「+」的小方块，高度和卡片一致。
    private var newButton: some View {
        let full = customCount >= CustomPresetRules.maximumCount
        return Button {
            if let id = fanController.createPreset() { editingID = id }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
                .frame(width: 40, height: 48)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            FanitoSettingsTheme.primaryText.opacity(0.22),
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )
                }
                .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 12, style: .continuous), isEnabled: !full)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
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
        VStack(alignment: .leading, spacing: FanitoSettingsSpace.sm) {
            FanSectionHeader(title: FanitoLocalization.string("Presets")) { EmptyView() }
            VStack(spacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    let isLast = rowIndex == rows.count - 1
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(0..<3, id: \.self) { column in
                            if column < row.count {
                                tile(row[column])
                            } else if isLast && column == row.count {
                                newButton.frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
                            }
                        }
                        // 满 3 张时「新建」放在这一行末尾的小方格里
                        if isLast && row.count == 3 { newButton } else { Color.clear.frame(width: 40, height: 1) }
                    }
                }
            }
            Text(FanitoLocalization.format(
                "Click a preset to edit its curve below. The panel holds up to %d presets, placed between Auto and Manual.",
                FanController.maximumPinnedCount
            ))
            .font(.system(size: 12))
            .foregroundStyle(FanitoSettingsTheme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, FanitoSettingsSpace.xs)
        }
        .alert(
            FanitoLocalization.string("Rename preset"),
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { preset in
            TextField(FanitoLocalization.string("Name"), text: $renameText)
            Button(FanitoLocalization.string("Rename")) { commitRename(preset) }
            Button(FanitoLocalization.string("Cancel"), role: .cancel) {}
        } message: { _ in
            if let renameProblem { Text(renameProblem) }
        }
        .confirmationDialog(
            FanitoLocalization.format("Delete “%@”?", deleting?.title ?? ""),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible,
            presenting: deleting
        ) { preset in
            Button(FanitoLocalization.string("Delete"), role: .destructive) { fanController.deletePreset(preset.id) }
            Button(FanitoLocalization.string("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(FanitoLocalization.string("The preset and its curve will be removed."))
        }
    }

    private func beginRename(_ preset: FanPreset) {
        renameText = preset.title
        renameProblem = nil
        renaming = preset
    }

    private func commitRename(_ preset: FanPreset) {
        guard let problem = fanController.renamePreset(preset.id, to: renameText) else { return }
        // 名字不合规：带着原因重新弹出
        renameProblem = problem.message
        DispatchQueue.main.async { renaming = preset }
    }
}

/// 一张预设小卡：图标、名字、运行 / 已放进面板标记，第二行是曲线概况。
private struct FanPresetTile: View {
    let preset: FanPreset
    let isEditing: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Image(systemName: preset.systemImage)
                        .font(.system(size: 12))
                        .foregroundStyle(isEditing ? FanitoSettingsTheme.primaryText : FanitoSettingsTheme.secondaryText)
                    Text(preset.title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(FanitoSettingsTheme.primaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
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
                Text(FanitoLocalization.format(
                    "Max %d%% · from %d°",
                    Int(preset.curve.peakPercent.rounded()),
                    Int((preset.curve.startCelsius ?? FanCurveProfile.minimumCelsius).rounded())
                ))
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            // 正在编辑：更深的描边
            .fanitoCard(
                in: shape,
                stroke: isEditing ? FanitoSettingsTheme.primaryText.opacity(0.55) : FanitoSettingsTheme.border,
                lineWidth: isEditing ? 1.5 : 0.5
            )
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
