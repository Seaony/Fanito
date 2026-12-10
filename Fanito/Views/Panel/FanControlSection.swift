import SwiftUI

/// 面板上半部分：风扇读数、模式切换、手动调速、控制服务提示
struct FanControlSection: View {
    @EnvironmentObject private var fanController: FanController
    @EnvironmentObject private var monitor: SystemMonitor
    /// 「以后再说」的选择，换模式时会重新提示
    /// 选中段在各模式之间滑动
    @Namespace private var modeSelection

    var body: some View {
        let fans = fanController.fans
        // 没风扇、没在控制、没错误时才整块隐藏；控制中读数暂缺仍要留着交还入口
        if !fans.isEmpty || fanController.isControlling || fanController.lastError != nil {
            VStack(spacing: 0) {
                if fans.isEmpty {
                    missingReadout
                } else {
                    fanCards(fans)
                }
                modePicker
                    .padding(.top, 12)
                infoRow
                if fanController.mode == .manual {
                    FanManualCard()
                        .padding(.top, 10)
                        .transition(FanitoMotion.disclosureTransition)
                }
                if showsServiceCard {
                    FanServiceCard(
                        state: fanController.serviceState,
                        onInstall: { fanController.installService() },
                        onOpenSettings: { fanController.openLoginItemsSettings() },
                        onRetry: { fanController.refreshServiceStatus() },
                        onReinstall: { fanController.installService() }
                    )
                    .padding(.top, 10)
                    .transition(FanitoMotion.disclosureTransition)
                }
                if let message = fanController.lastError {
                    FanErrorCard(message: message) { fanController.clearError() }
                        .padding(.top, 10)
                        .transition(FanitoMotion.disclosureTransition)
                }
            }
            .fanitoAnimation(FanitoMotion.disclosure, value: fanController.mode)
            .fanitoAnimation(FanitoMotion.disclosure, value: showsServiceCard)
            .fanitoAnimation(FanitoMotion.disclosure, value: fanController.lastError)
            .onAppear { fanController.refreshServiceStatus() }
        }
    }

    // MARK: 风扇读数

    private func fanCards(_ fans: [FanUsage]) -> some View {
        // 没有卡片分隔，两列之间靠留白分开
        let columns = [GridItem(.flexible(), spacing: 24), GridItem(.flexible(), spacing: 24)]
        return LazyVGrid(columns: fans.count == 1 ? [GridItem(.flexible())] : columns, spacing: 16) {
            ForEach(Array(fans.enumerated()), id: \.element.id) { offset, fan in
                FanReadoutCard(
                    name: FanLabel.title(for: fan, count: fans.count),
                    rpm: fan.revolutionsPerMinute,
                    minimumRPM: fan.minimumRPM,
                    maximumRPM: fan.maximumRPM,
                    targetRPM: targetRPM(fan, offset: offset),
                    mirrored: fans.count > 1 && offset % 2 == 1,
                    isActive: monitor.isPanelVisible
                )
            }
        }
    }

    private var missingReadout: some View {
        Text(FanitoLocalization.string("Fan readings unavailable"))
            .font(.system(size: 12))
            .foregroundStyle(FanitoPalette.foregroundSecondary)
            .frame(maxWidth: .infinity, minHeight: 56)
    }

    /// 自动模式用 SMC 里 macOS 的目标；Fanito 控制时用算出来的目标
    private func targetRPM(_ fan: FanUsage, offset: Int) -> Double? {
        if fanController.isControlling, fanController.targetRPMs.indices.contains(offset),
           let target = fanController.targetRPMs[offset] {
            return target
        }
        return fan.targetRPM
    }

    // MARK: 模式胶囊

    /// 只有文字；放不下时全部统一换小一号，各段始终同一字号、不缩放
    private var modePicker: some View {
        ViewThatFits(in: .horizontal) {
            modeRow(variant: 0, fontSize: 11.5, padding: 8)
            modeRow(variant: 1, fontSize: 10.5, padding: 5)
        }
        .padding(3)
        // 圆角矩形，不用胶囊；选中段圆角 = 底槽圆角 9 - 内边距 3
        .fanitoFrostedTrack(in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(FanitoLocalization.string("Fan mode"))
    }

    /// variant 区分 ViewThatFits 的几种排法，各自用一组滑动选中段
    private func modeRow(variant: Int, fontSize: CGFloat, padding: CGFloat) -> some View {
        let chip = { (title: String, selected: Bool, action: @escaping () -> Void) in
            modeChip(title: title, selected: selected, variant: variant, fontSize: fontSize, padding: padding, action: action)
        }
        return FanModeRowLayout {
            chip(FanitoLocalization.string("Auto"), fanController.mode == .automatic) {
                fanController.selectAutomatic()
            }
            ForEach(fanController.pinnedPresets) { preset in
                chip(preset.title, fanController.mode == .preset(preset.id)) {
                    fanController.selectPreset(preset.id)
                }
            }
            chip(FanitoLocalization.string("Manual"), fanController.mode == .manual) {
                fanController.selectManual()
            }
        }
    }

    @ViewBuilder
    private func modeChip(
        title: String,
        selected: Bool,
        variant: Int,
        fontSize: CGFloat,
        padding: CGFloat,
        action: @escaping () -> Void
    ) -> some View {
        // 隐藏的粗体文字撑出固定宽度，选中切换时不抖
        let label = ZStack {
            Text(title).font(.system(size: fontSize, weight: .semibold)).hidden()
            Text(title).font(.system(size: fontSize, weight: selected ? .semibold : .medium))
        }
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(selected ? FanitoPalette.foreground : FanitoPalette.foregroundSecondary)
        .padding(.horizontal, padding)
        .frame(maxWidth: .infinity)
        .frame(height: 22)
        .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 6, style: .continuous), isEnabled: !selected)
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        Button(action: action) {
            label.background {
                if selected {
                    FanitoFrostedSelection(cornerRadius: 6)
                        .matchedGeometryEffect(id: variant, in: modeSelection)
                }
            }
        }
        .buttonStyle(FanitoPressButtonStyle(scale: 0.96))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: 说明行

    @ViewBuilder
    private var infoRow: some View {
        switch fanController.mode {
        case .automatic:
            if !fanController.isControlling {
                infoLine {
                    Text(FanitoLocalization.string("macOS adjusts on its own; fans may stop when it is cool"))
                }
            } else if fanController.isApplying {
                // 交还还在进行，右侧转圈写「正在交还」
                infoLine { EmptyView() }
            } else {
                // 交还没被硬件确认，风扇仍在 Fanito 手里，原因看下面的出错提示
                infoLine {
                    Text(FanitoLocalization.string("Not handed back yet; Fanito is still controlling the fans"))
                }
            }
        case .preset(let id):
            infoLine {
                presetSummary(id)
            }
        case .manual:
            if fanController.isApplying {
                infoLine { EmptyView() }
            }
        }
    }

    private func infoLine<Leading: View>(@ViewBuilder leading: () -> Leading) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            leading()
                .lineLimit(2)
            Spacer(minLength: 0)
            if fanController.isApplying {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(FanitoLocalization.string(
                        fanController.mode == .automatic ? "Handing back to macOS…" : "Applying…"
                    ))
                }
                .fixedSize()
            } else if case .preset = fanController.mode, let targets = targetsText {
                Text(targets)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(FanitoPalette.foregroundSecondary)
        .padding(.horizontal, 4)
        .padding(.top, 8)
    }

    private func presetSummary(_ id: CoolingPresetID) -> Text {
        let source = fanController.curve(for: id).sensor.title
        let temperature = fanController.controlTemperature.map(PanelFormat.degrees) ?? "—"
        var text = AttributedString(FanitoLocalization.format("Adjusting by %@ at %@", source, temperature))
        if let range = text.range(of: temperature) {
            text[range].font = .system(size: 11, weight: .semibold)
            text[range].foregroundColor = FanitoPalette.foreground
        }
        return Text(text)
    }

    /// 「目标 2400 · 2600」；有风扇读不到目标时不显示
    private var targetsText: String? {
        let values = fanController.fans.enumerated().compactMap { offset, fan in
            targetRPM(fan, offset: offset)
        }
        guard !values.isEmpty, values.count == fanController.fans.count else { return nil }
        return FanitoLocalization.format("Target %@", values.map(PanelFormat.rpm).joined(separator: " · "))
    }

    // MARK: 控制服务

    private var showsServiceCard: Bool {
        switch fanController.serviceState {
        // 没装好就调不了风扇，提示不给关
        case .notInstalled, .requiresApproval, .unavailable: true
        case .checking, .ready: false
        }
    }
}

/// 模式胶囊的排布：各段按自然宽度排，富余宽度平均分给每段
private struct FanModeRowLayout: Layout {
    private let spacing: CGFloat = 2

    private func natural(_ subviews: Subviews) -> (widths: [CGFloat], total: CGFloat) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        return (widths, widths.reduce(0, +) + spacing * CGFloat(max(0, widths.count - 1)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = natural(subviews).total
        return CGSize(width: max(proposal.width ?? total, total), height: 22)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (widths, total) = natural(subviews)
        guard !subviews.isEmpty else { return }
        let extra = max(0, bounds.width - total) / CGFloat(subviews.count)
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            let width = widths[index] + extra
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: 22))
            x += width + spacing
        }
    }
}
