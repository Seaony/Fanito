import SwiftUI

/// 设置页小节标题，样式和分组标题一致。
struct FanSectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: FanitoSettingsSpace.sm) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: FanitoSettingsSpace.sm)
            trailing
        }
        .padding(.horizontal, FanitoSettingsSpace.xs)
    }
}

/// 预设编辑卡：标题行、读数、曲线图、控制点编辑行、温度来源和「放在面板里」，卡片下面是操作说明。
struct FanCurveSection: View {
    let presetID: CoolingPresetID
    let actions: FanPresetActions
    @EnvironmentObject private var fanController: FanController
    @AppStorage(PreferenceKey.temperatureAlertThreshold) private var alertThreshold = 80.0
    @AppStorage(PreferenceKey.notificationAlerts) private var notificationAlerts = false
    @State private var selectedPointID: UUID?

    private var preset: FanPreset? { fanController.presets.first { $0.id == presetID } }
    private var curve: FanCurveProfile { fanController.curve(for: presetID) }
    private var points: [FanCurvePoint] { curve.points.sorted { $0.celsius < $1.celsius } }

    /// 当前选中点的序号；没选或选中的点已不存在时取第一个。
    private var selectedIndex: Int? {
        guard !points.isEmpty else { return nil }
        return points.firstIndex { $0.id == selectedPointID } ?? 0
    }

    private var isPinned: Bool { preset?.isPinned ?? false }
    private var pinnedIsFull: Bool { fanController.pinnedPresets.count >= FanController.maximumPinnedCount }

    /// 温度提醒只比较 CPU 温度，且要开着通知横幅才会发，满足才画提醒区
    private var alertCelsius: Double? {
        notificationAlerts && (curve.sensor == .cpu || curve.sensor == .maxChip)
            ? (alertThreshold == 0 ? 80 : alertThreshold) : nil
    }

    /// 曲线图只在提醒温度落在图内时画红区，说明跟着它走
    private var showsAlertBand: Bool {
        alertCelsius.map { $0 < FanCurveProfile.maximumCelsius } ?? false
    }

    var body: some View {
        FanitoFormSection {
            VStack(alignment: .leading, spacing: FanitoSettingsSpace.sm) {
                header
                chart
            }
            inspector
            FanitoSideRow(FanitoLocalization.string("Temperature source")) { sourcePicker }
            pinToggle
        } footer: {
            Text(
                FanitoLocalization.string(
                    "Drag a control point to adjust it. Select one and use the arrow keys to fine-tune. 0% is the fan's minimum speed."
                ) + (showsAlertBand ? " " + FanitoLocalization.string("The red area is the CPU temperature alert.") : "")
            )
        }
        .onChange(of: presetID) { selectedPointID = nil }
    }

    // MARK: - 标题行

    private var header: some View {
        HStack(spacing: FanitoSettingsSpace.sm) {
            if let preset {
                Image(systemName: preset.systemImage)
                    .font(.system(size: 14))
                    .accessibilityHidden(true)
                Text(preset.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                if preset.isRunning {
                    HStack(spacing: 5) {
                        Circle().fill(FanitoSettingsTheme.accent).frame(width: 6, height: 6)
                        Text(FanitoLocalization.string("Running"))
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .padding(.leading, 2)
                }
                Text(FanPresetMarks.summary(preset))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .lineLimit(1)
                    .padding(.leading, 2)
            }
            Spacer(minLength: FanitoSettingsSpace.sm)
            Button(FanitoLocalization.string("Reset to Default")) {
                fanController.resetToFactory(presetID)
            }
            .buttonStyle(FanitoFlatButtonStyle())
            .fixedSize()
            .disabled(fanController.hasFactoryCurve(presetID))
            if let preset, !preset.isBuiltIn { moreMenu(preset) }
        }
        .foregroundStyle(FanitoSettingsTheme.primaryText)
    }

    /// 自定义预设的重命名、删除
    private func moreMenu(_ preset: FanPreset) -> some View {
        Menu {
            Button(FanitoLocalization.string("Rename…")) { actions.rename(preset) }
            Divider()
            Button(FanitoLocalization.string("Delete…"), role: .destructive) { actions.delete(preset) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FanitoFlatButtonStyle(compact: true))
        .fixedSize()
        .help(FanitoLocalization.string("More"))
        .accessibilityLabel(FanitoLocalization.string("More"))
    }

    private var pinToggle: some View {
        Toggle(
            isOn: Binding(
                get: { isPinned },
                set: { fanController.setPinned(presetID, $0) }
            )
        ) {
            FanitoSettingsRowLabel(
                title: FanitoLocalization.string("Show in panel"),
                detail: FanitoLocalization.format(
                    "The panel holds up to %d presets, placed between Auto and Manual.",
                    FanController.maximumPinnedCount
                )
            )
        }
        .disabled(!isPinned && pinnedIsFull)
        .help(
            !isPinned && pinnedIsFull
                ? FanitoLocalization.format(
                    "The panel holds at most %d presets. Remove one first.", FanController.maximumPinnedCount
                )
                : ""
        )
    }

    private var sourcePicker: some View {
        FanitoMenuPicker(
            title: FanitoLocalization.string("Temperature source"),
            selection: Binding(
                get: { curve.sensor },
                set: { sensor in
                    var next = curve
                    next.sensor = sensor
                    fanController.updateCurve(next, for: presetID)
                }
            ),
            options: FanCurveSensor.selectable(reading: fanController.temperatureReading, current: curve.sensor)
                .map { ($0, sensorTitle($0)) }
        )
        .fixedSize()
    }

    /// 没有读数的来源标明「无读数」，避免被当成正在工作。
    private func sensorTitle(_ sensor: FanCurveSensor) -> String {
        guard let reading = fanController.temperatureReading, !sensor.hasReading(in: reading) else {
            return sensor.title
        }
        return FanitoLocalization.format("%@ (no reading)", sensor.title)
    }

    // MARK: - 曲线图

    private var chart: some View {
        // 运行中的预设显示控制器实际下发的值，其余显示按曲线推算的预估
        let running = preset?.isRunning ?? false
        let now: (celsius: Double, percent: Double)? = running
            ? zip2(fanController.controlTemperature, fanController.curveOutputPercent)
            : fanController.outputPercent(for: presetID)
        let target: String? = running
            ? Self.rpmText(fanController.targetRPMs)
            : now.flatMap { FanCurveEditing.rpmText(forPercent: $0.percent, fans: fanController.fans) }
        let reading: String? = now.map { now in
            // 温度向下取整，和提醒页的「现在」一致：79.8° 还没到 80° 的阈值
            let base = FanitoLocalization.format("Now %d° → %d%%", Int(now.celsius.rounded(.down)), Int(now.percent.rounded()))
                + (target.map { " · " + FanitoLocalization.format("Target %@", $0) } ?? "")
            return running ? base : FanitoLocalization.format("Estimated · %@", base)
        }
        return VStack(alignment: .leading, spacing: 2) {
            // 读数单独一行放在图上方，没有读数时也留着高度，避免版面跳动
            HStack(spacing: 6) {
                if reading != nil {
                    Circle().fill(FanitoSettingsTheme.accent).frame(width: 6, height: 6)
                }
                Text(reading ?? " ")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.leading, 34)
            .frame(maxWidth: .infinity, minHeight: 16, alignment: .leading)
            FanCurveCanvas(
            curve: curve,
            selectedPointID: Binding(
                get: { selectedIndex.map { points[$0].id } },
                set: { selectedPointID = $0 }
            ),
            current: now.map { ($0.celsius, $0.percent) },
            alertCelsius: alertCelsius,
            onChange: commit
            )
            .frame(height: 214)
        }
    }

    private func zip2(_ celsius: Double?, _ percent: Double?) -> (celsius: Double, percent: Double)? {
        guard let celsius, let percent else { return nil }
        return (celsius, percent)
    }

    /// 控制器给每个风扇算好的目标转速，如「2400 · 2600 rpm」。
    private static func rpmText(_ targets: [Double?]) -> String? {
        let values = targets.compactMap { $0 }.map { String(Int($0.rounded())) }
        return values.isEmpty ? nil : values.joined(separator: " · ") + " rpm"
    }

    private func commit(_ id: UUID, _ celsius: Double, _ percent: Double) {
        fanController.updateCurve(FanCurveEditing.replacing(id, celsius: celsius, percent: percent, in: curve), for: presetID)
    }

    // MARK: - 控制点编辑行

    @ViewBuilder
    private var inspector: some View {
        if let index = selectedIndex {
            let point = points[index]
            let range = FanCurveEditing.celsiusRange(in: points, at: index)
            HStack(spacing: 14) {
                Text(FanitoLocalization.format("Point %d of %d", index + 1, points.count))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.primaryText)
                    .lineLimit(1)
                    .fixedSize()
                stepper(
                    FanitoLocalization.string("Temp"),
                    value: Binding(
                        get: { Int(point.celsius.rounded()) },
                        set: { commit(point.id, Double($0), point.percent) }
                    ),
                    range: Int(range.lowerBound)...Int(range.upperBound),
                    text: "\(Int(point.celsius.rounded()))°", width: 36
                )
                stepper(
                    FanitoLocalization.string("Speed"),
                    value: Binding(
                        get: { Int(point.percent.rounded()) },
                        set: { commit(point.id, point.celsius, Double($0)) }
                    ),
                    range: 0...100,
                    text: "\(Int(point.percent.rounded()))%", width: 36
                )
                Text(
                    FanCurveEditing.rpmText(forPercent: point.percent, fans: fanController.fans)
                        .map { FanitoLocalization.format("About %@", $0) } ?? "—"
                )
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Button(action: { addPoint(after: point) }) {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(FanitoFlatButtonStyle(compact: true))
                    .disabled(curve.insertingPoint(after: point.id) == nil)
                    .help(FanitoLocalization.string("Add a control point after this one"))
                    .accessibilityLabel(FanitoLocalization.string("Add a control point after this one"))
                    Button(action: { removePoint(point, index: index) }) {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(FanitoFlatButtonStyle(compact: true))
                    .disabled(curve.removingPoint(point.id) == nil)
                    .help(FanitoLocalization.string("Remove this control point"))
                    .accessibilityLabel(FanitoLocalization.string("Remove this control point"))
                }
            }
        }
    }

    private func stepper(
        _ title: String, value: Binding<Int>, range: ClosedRange<Int>, text: String, width: CGFloat
    ) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.system(size: 12))
                .foregroundStyle(FanitoSettingsTheme.secondaryText)
            Stepper(value: value, in: range) {
                Text(text)
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.primaryText)
                    .frame(width: width, alignment: .trailing)
            }
            .fixedSize()
            .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 6, style: .continuous), outset: 2)
            .fanitoPointingHand()
            .accessibilityLabel(title)
            .accessibilityValue(text)
        }
    }

    private func addPoint(after point: FanCurvePoint) {
        guard let next = curve.insertingPoint(after: point.id) else { return }
        let oldIDs = Set(curve.points.map(\.id))
        fanController.updateCurve(next, for: presetID)
        selectedPointID = next.points.first { !oldIDs.contains($0.id) }?.id
    }

    private func removePoint(_ point: FanCurvePoint, index: Int) {
        guard let next = curve.removingPoint(point.id) else { return }
        selectedPointID = points[index > 0 ? index - 1 : 1].id
        fanController.updateCurve(next, for: presetID)
    }
}
