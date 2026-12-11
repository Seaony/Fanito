import SwiftUI

/// 温度图的时间范围
private enum TemperatureRange: TimeInterval, CaseIterable, Identifiable {
    case tenMinutes = 600
    case thirtyMinutes = 1800
    case oneHour = 3600

    var id: TimeInterval { rawValue }

    var title: String {
        switch self {
        case .tenMinutes: FanitoLocalization.string("10 min")
        case .thirtyMinutes: FanitoLocalization.string("30 min")
        case .oneHour: FanitoLocalization.string("1 h")
        }
    }
}

/// 四条温度线用同一种灰，靠深浅、粗细和虚线区分
private enum TemperatureSeries: CaseIterable, Identifiable {
    case cpu, gpu, ssd, battery

    var id: Self { self }

    var title: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .ssd: "SSD"
        case .battery: FanitoLocalization.string("Battery")
        }
    }

    var opacity: Double {
        switch self {
        case .cpu: 0.95
        case .gpu: 0.6
        case .ssd, .battery: 0.42
        }
    }

    var lineWidth: CGFloat {
        switch self {
        case .cpu: 2
        case .gpu, .battery: 1.6
        case .ssd: 1.4
        }
    }

    var dash: [CGFloat] {
        switch self {
        case .cpu, .gpu: []
        case .ssd: [4, 3]
        case .battery: [0.1, 3.2]
        }
    }

    var value: (SystemMonitor.ThermalSample) -> Double? {
        switch self {
        case .cpu: { $0.cpu }
        case .gpu: { $0.gpu }
        case .ssd: { $0.ssd }
        case .battery: { $0.battery }
        }
    }

    var style: StrokeStyle {
        StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round, dash: dash)
    }

    var color: Color { FanitoPalette.foreground.opacity(opacity) }
}

/// 按 (thermalRevision, range) 缓存单遍分桶结果，鼠标悬停或非温度变动时 0 次遍历 720 点
private final class ThermalChartCache {
    struct Data {
        let start: Date
        let end: Date
        let startLabel: String
        let middleLabel: String
        let isEmptyWindow: Bool
        let lines: [(TemperatureSeries, [Double?])]
        let fans: [Double?]
        let fanPercents: [Double?]
        let peak: Double?
        let hasBattery: Bool
        let hasTemperature: Bool
        let hasFans: Bool
        let domain: ClosedRange<Double>
        let ticks: [Double]
    }

    private var cachedRevision: UInt64 = .max
    private var cachedRange: TemperatureRange?
    private var cachedData: Data?

    private static let timeAxisFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "H:mm"
        return formatter
    }()

    func data(
        history: [SystemMonitor.ThermalSample],
        revision: UInt64,
        range: TemperatureRange,
        lineBinCount: Int,
        fanColumnCount: Int
    ) -> Data {
        if let cachedData, cachedRevision == revision, cachedRange == range {
            return cachedData
        }
        let computed = Self.build(
            history: history,
            range: range,
            lineBinCount: lineBinCount,
            fanColumnCount: fanColumnCount
        )
        cachedRevision = revision
        cachedRange = range
        cachedData = computed
        return computed
    }

    /// 单遍遍历历史样本同时完成 4 条温度线、风扇转速、风扇百分比、峰值、值域和坐标刻度计算
    private static func build(
        history: [SystemMonitor.ThermalSample],
        range: TemperatureRange,
        lineBinCount: Int,
        fanColumnCount: Int
    ) -> Data {
        let end = history.last?.date ?? Date()
        let windowDuration = range.rawValue
        let start = end.addingTimeInterval(-windowDuration)
        let middle = start.addingTimeInterval(windowDuration / 2)

        var cpuSums = [Double](repeating: 0, count: lineBinCount)
        var cpuCounts = [Int](repeating: 0, count: lineBinCount)
        var gpuSums = [Double](repeating: 0, count: lineBinCount)
        var gpuCounts = [Int](repeating: 0, count: lineBinCount)
        var ssdSums = [Double](repeating: 0, count: lineBinCount)
        var ssdCounts = [Int](repeating: 0, count: lineBinCount)
        var batSums = [Double](repeating: 0, count: lineBinCount)
        var batCounts = [Int](repeating: 0, count: lineBinCount)

        var fanRPMSums = [Double](repeating: 0, count: fanColumnCount)
        var fanRPMCounts = [Int](repeating: 0, count: fanColumnCount)
        var fanPctSums = [Double](repeating: 0, count: fanColumnCount)
        var fanPctCounts = [Int](repeating: 0, count: fanColumnCount)

        var hasBattery = false
        var peak: Double?
        var windowCount = 0

        let invWindow = 1.0 / windowDuration
        let lineScale = Double(lineBinCount)
        let fanScale = Double(fanColumnCount)

        for sample in history {
            if sample.battery != nil { hasBattery = true }
            let offset = sample.date.timeIntervalSince(start)
            guard offset >= 0 else { continue }
            windowCount += 1

            if let p = sample.peak {
                peak = peak.map { max($0, p) } ?? p
            }

            let fraction = offset * invWindow
            let lineIdx = min(lineBinCount - 1, max(0, Int(fraction * lineScale)))
            if let v = sample.cpu, v.isFinite { cpuSums[lineIdx] += v; cpuCounts[lineIdx] += 1 }
            if let v = sample.gpu, v.isFinite { gpuSums[lineIdx] += v; gpuCounts[lineIdx] += 1 }
            if let v = sample.ssd, v.isFinite { ssdSums[lineIdx] += v; ssdCounts[lineIdx] += 1 }
            if let v = sample.battery, v.isFinite { batSums[lineIdx] += v; batCounts[lineIdx] += 1 }

            let fanIdx = min(fanColumnCount - 1, max(0, Int(fraction * fanScale)))
            if !sample.fanRPM.isEmpty {
                var sum = 0.0
                for rpm in sample.fanRPM { sum += rpm }
                let avg = sum / Double(sample.fanRPM.count)
                if avg.isFinite {
                    fanRPMSums[fanIdx] += avg
                    fanRPMCounts[fanIdx] += 1
                }
            }
            if let pct = sample.fanPercent, pct.isFinite {
                fanPctSums[fanIdx] += pct
                fanPctCounts[fanIdx] += 1
            }
        }

        var minTemp = Double.infinity
        var maxTemp = -Double.infinity
        func finalizeBins(_ sums: [Double], _ counts: [Int], trackRange: Bool) -> [Double?] {
            var out = [Double?](repeating: nil, count: sums.count)
            for i in 0..<sums.count where counts[i] > 0 {
                let v = sums[i] / Double(counts[i])
                out[i] = v
                if trackRange {
                    if v < minTemp { minTemp = v }
                    if v > maxTemp { maxTemp = v }
                }
            }
            return out
        }

        let cpuLine = finalizeBins(cpuSums, cpuCounts, trackRange: true)
        let gpuLine = finalizeBins(gpuSums, gpuCounts, trackRange: true)
        let ssdLine = finalizeBins(ssdSums, ssdCounts, trackRange: true)
        let batLine = finalizeBins(batSums, batCounts, trackRange: true)
        let fanLine = finalizeBins(fanRPMSums, fanRPMCounts, trackRange: false)
        let fanPctLine = finalizeBins(fanPctSums, fanPctCounts, trackRange: false)

        let hasTemperature = minTemp.isFinite && maxTemp.isFinite
        let hasFans = fanPctCounts.contains { $0 > 0 }
        let domain = Self.domain(low: hasTemperature ? minTemp : nil, high: hasTemperature ? maxTemp : nil)
        let ticks = Self.ticks(in: domain)

        return Data(
            start: start,
            end: end,
            startLabel: timeAxisFormatter.string(from: start),
            middleLabel: timeAxisFormatter.string(from: middle),
            isEmptyWindow: windowCount == 0,
            lines: [(.cpu, cpuLine), (.gpu, gpuLine), (.ssd, ssdLine), (.battery, batLine)],
            fans: fanLine,
            fanPercents: fanPctLine,
            peak: peak,
            hasBattery: hasBattery,
            hasTemperature: hasTemperature,
            hasFans: hasFans,
            domain: domain,
            ticks: ticks
        )
    }

    private static func domain(low: Double?, high: Double?) -> ClosedRange<Double> {
        guard let low, let high else { return 30...70 }
        let lower = ((low - 2) / 5).rounded(.down) * 5
        var upper = ((high + 2) / 5).rounded(.up) * 5
        if upper - lower < 20 { upper = lower + 20 }
        return lower...upper
    }

    private static func ticks(in domain: ClosedRange<Double>) -> [Double] {
        let span = domain.upperBound - domain.lowerBound
        let step = [5.0, 10, 20, 25, 50].first { span / $0 <= 4 } ?? 50
        var tick = (domain.lowerBound / step).rounded(.up) * step
        var result: [Double] = []
        while tick <= domain.upperBound {
            result.append(tick)
            tick += step
        }
        return result
    }
}

struct TemperatureSection: View {
    @EnvironmentObject private var monitor: SystemMonitor
    @State private var range = TemperatureRange.tenMinutes
    /// 选中段在各时间段之间滑动
    @Namespace private var rangeSelection
    /// 指针落在温度曲线上的离散桶号（同一桶内移动不触发重绘）
    @State private var hoveredTempIndex: Int?
    /// 指针指着的风扇柱
    @State private var fanHover: Int?
    @State private var cache = ThermalChartCache()

    private static let axisWidth: CGFloat = 30
    private static let plotHeight: CGFloat = 88
    private static let fanColumnCount = 48
    private static let lineBinCount = 120

    var body: some View {
        let history = monitor.thermalHistory
        let chart = cache.data(
            history: history,
            revision: monitor.thermalRevision,
            range: range,
            lineBinCount: Self.lineBinCount,
            fanColumnCount: Self.fanColumnCount
        )
        let latest = history.last

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(FanitoLocalization.string("Temperature"))
                    .font(.system(size: 13, weight: .semibold))
                if let peak = chart.peak {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(FanitoLocalization.string("Peak"))
                            .foregroundStyle(FanitoPalette.foregroundSecondary)
                        Text(PanelFormat.degrees(peak))
                            .fontWeight(.semibold)
                            .fanitoNumericTransition(Int(peak.rounded()))
                    }
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .help(FanitoLocalization.string("Highest CPU, GPU, SSD or battery temperature in this time range."))
                }
                Spacer(minLength: 6)
                rangePicker
            }
            .frame(minHeight: 24)

            legend(latest: latest, hasBattery: chart.hasBattery)
                .padding(.top, 6)

            if chart.isEmptyWindow || (!chart.hasTemperature && !chart.hasFans) {
                Text(FanitoLocalization.string("Waiting for sensors"))
                    .font(.system(size: 11))
                    .foregroundStyle(FanitoPalette.foregroundTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.plotHeight + 6 + 8 + 46)
            } else {
                if chart.hasTemperature {
                    // 指到没数据的空档（睡眠、Fanito 没开）时不出竖线和浮层
                    let hoverIndex = hoveredTempIndex.flatMap { index in
                        chart.lines.contains { $0.1[index] != nil } ? index : nil
                    }
                    temperaturePlot(chart, hoverIndex: hoverIndex)
                        .frame(height: Self.plotHeight + 6)
                        .overlay {
                            temperatureHoverLayer(index: hoverIndex) { index in
                                temperatureTooltip(index: index, lines: chart.lines, start: chart.start, hasBattery: chart.hasBattery)
                            }
                        }
                        .padding(.top, 2)
                } else {
                    Text(FanitoLocalization.string("Waiting for temperature readings"))
                        .font(.system(size: 11))
                        .foregroundStyle(FanitoPalette.foregroundTertiary)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.plotHeight + 6)
                        .padding(.top, 2)
                }
                if chart.hasFans {
                    fanPlot(chart.fanPercents, rpms: chart.fans, start: chart.start)
                        .frame(height: 26)
                        .padding(.top, 8)
                }
                timeAxis(startLabel: chart.startLabel, middleLabel: chart.middleLabel)
                    .padding(.top, 4)
            }
        }
    }

    // MARK: 时间范围

    private var rangePicker: some View {
        HStack(spacing: 4) {
            ForEach(TemperatureRange.allCases) { option in
                let selected = option == range
                Button {
                    range = option
                } label: {
                    rangeChip(option.title, selected: selected)
                }
                .buttonStyle(FanitoPressButtonStyle(scale: 0.96))
            }
        }
        .fanitoAnimation(FanitoMotion.standard, value: range)
    }

    /// 每段是一个磨砂小圆角矩形，选中段是浅一档的实心圆角矩形
    private func rangeChip(_ title: String, selected: Bool) -> some View {
        Text(title)
            .font(.system(size: 11, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? FanitoPalette.foreground : FanitoPalette.foregroundSecondary)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(FanitoPalette.chip)
                if selected {
                    FanitoFrostedSelection(cornerRadius: 6)
                        .matchedGeometryEffect(id: "range", in: rangeSelection)
                }
            }
            .fanitoHoverHighlight(in: RoundedRectangle(cornerRadius: 6, style: .continuous), isEnabled: !selected)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    // MARK: 图例

    private func legend(latest: SystemMonitor.ThermalSample?, hasBattery: Bool) -> some View {
        HStack(spacing: 14) {
            ForEach(TemperatureSeries.allCases.filter { $0 != .battery || hasBattery }) { series in
                let value = latest.flatMap(series.value)
                HStack(spacing: 5) {
                    Path { path in
                        path.move(to: CGPoint(x: 1, y: 2))
                        path.addLine(to: CGPoint(x: 13, y: 2))
                    }
                    .stroke(series.color, style: series.style)
                    .frame(width: 14, height: 4)
                    Text(series.title)
                        .foregroundStyle(FanitoPalette.foregroundSecondary)
                    Text(value.map(PanelFormat.degrees) ?? "—")
                        .fontWeight(.semibold)
                        .fanitoNumericTransition(value)
                }
                .font(.system(size: 12))
                .monospacedDigit()
                .lineLimit(1)
                .opacity(value == nil ? 0.45 : 1)
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: 温度折线

    private func temperaturePlot(_ chart: ThermalChartCache.Data, hoverIndex: Int?) -> some View {
        let domain = chart.domain
        let ticks = chart.ticks
        let lines = chart.lines
        return GeometryReader { proxy in
            let plot = CGRect(
                x: 0,
                y: 3,
                width: max(1, proxy.size.width - Self.axisWidth),
                height: Self.plotHeight
            )
            ZStack(alignment: .topLeading) {
                // 网格线、4 条平滑折线与终点圆点合并在单个 Canvas 里绘制
                Canvas { context, _ in
                    for tick in ticks {
                        let y = Self.yPosition(tick, domain: domain, in: plot)
                        var grid = Path()
                        grid.move(to: CGPoint(x: plot.minX, y: y))
                        grid.addLine(to: CGPoint(x: plot.maxX, y: y))
                        context.stroke(grid, with: .color(FanitoPalette.line), lineWidth: 1)
                    }
                    // 先画淡的，CPU 最后画在最上面
                    for (series, values) in lines.reversed() {
                        let runs = Self.points(values, domain: domain, in: plot)
                        guard !runs.isEmpty else { continue }
                        context.stroke(Self.smoothPath(runs), with: .color(series.color), style: series.style)
                    }
                    if let last = lines[0].1.last, let value = last {
                        let y = Self.yPosition(value, domain: domain, in: plot)
                        context.fill(
                            Path(ellipseIn: CGRect(x: plot.maxX - 3, y: y - 3, width: 6, height: 6)),
                            with: .color(TemperatureSeries.cpu.color)
                        )
                    }
                    if let hoverIndex {
                        let x = plot.minX + CGFloat(hoverIndex) / CGFloat(Self.lineBinCount - 1) * plot.width
                        for (series, values) in lines {
                            if values.indices.contains(hoverIndex), let value = values[hoverIndex] {
                                let y = Self.yPosition(value, domain: domain, in: plot)
                                context.fill(
                                    Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)),
                                    with: .color(series.color)
                                )
                            }
                        }
                    }
                }
                ForEach(ticks, id: \.self) { tick in
                    let y = Self.yPosition(tick, domain: domain, in: plot)
                    Text(PanelFormat.degrees(tick))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(FanitoPalette.foregroundTertiary)
                        .lineLimit(1)
                        .frame(width: Self.axisWidth - 4, alignment: .leading)
                        .position(x: plot.maxX + 4 + (Self.axisWidth - 4) / 2, y: y)
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(FanitoLocalization.string("Temperature"))
    }

    /// 把一条序列拆成连续的点段；缺得太久（睡眠、重启）就断开
    private static func points(_ values: [Double?], domain: ClosedRange<Double>, in plot: CGRect) -> [[CGPoint]] {
        var runs: [[CGPoint]] = []
        var current: [CGPoint] = []
        var lastIndex: Int?
        let divisor = CGFloat(max(1, values.count - 1))
        for (index, value) in values.enumerated() {
            guard let value else { continue }
            if let lastIndex, index - lastIndex > 3, !current.isEmpty {
                runs.append(current)
                current = []
            }
            let x = plot.minX + CGFloat(index) / divisor * plot.width
            current.append(CGPoint(x: x, y: Self.yPosition(value, domain: domain, in: plot)))
            lastIndex = index
        }
        if !current.isEmpty { runs.append(current) }
        return runs
    }

    // MARK: 风扇转速柱

    /// values 是每根柱的百分比（0…100），rpms 是同一时段的平均转速，只用在浮层里
    private func fanPlot(_ values: [Double?], rpms: [Double?], start: Date) -> some View {
        GeometryReader { proxy in
            let plotWidth = max(1, proxy.size.width - Self.axisWidth)
            let gap: CGFloat = 2
            let barWidth = (plotWidth - gap * CGFloat(values.count - 1)) / CGFloat(values.count)
            // 空档没有柱子，不出浮层
            let hoverIndex = fanHover.flatMap { values[$0] == nil ? nil : $0 }
            ZStack(alignment: .topLeading) {
                Color.clear
                    .frame(width: plotWidth)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let index = min(values.count - 1, max(0, Int(location.x / (barWidth + gap))))
                            if index != fanHover { fanHover = index }
                        case .ended:
                            fanHover = nil
                        }
                    }
                Canvas { context, size in
                    let height = size.height
                    for index in values.indices {
                        guard let value = values[index] else { continue }
                        let fraction = min(1, max(0, value / 100))
                        let barHeight = max(2, fraction * height)
                        let rect = CGRect(
                            x: CGFloat(index) * (barWidth + gap),
                            y: height - barHeight,
                            width: barWidth,
                            height: barHeight
                        )
                        let opacity = index == hoverIndex
                            ? 1.0
                            : (0.2 + 0.72 * fraction) * (hoverIndex == nil ? 1.0 : 0.45)
                        context.fill(
                            Path(roundedRect: rect, cornerRadius: 1.5, style: .continuous),
                            with: .color(FanitoPalette.foreground.opacity(opacity))
                        )
                    }
                }
                .allowsHitTesting(false)
                Text(FanitoLocalization.string("Fans"))
                    .font(.system(size: 10))
                    .foregroundStyle(FanitoPalette.foregroundTertiary)
                    .lineLimit(1)
                    .frame(width: Self.axisWidth - 4, alignment: .leading)
                    .position(x: plotWidth + 4 + (Self.axisWidth - 4) / 2, y: proxy.size.height / 2)
                    .allowsHitTesting(false)
            }
            .chartTooltip(
                hoverIndex.map { index in
                    let time = start.addingTimeInterval((Double(index) + 0.5) * range.rawValue / Double(values.count))
                    return ChartTooltip(title: ChartTooltip.time(time), rows: [
                        .init(name: FanitoLocalization.string("Fans"),
                              value: Self.fanTooltipValue(rpm: rpms[index], percent: values[index])),
                    ])
                },
                at: hoverIndex.map { CGFloat($0) * (barWidth + gap) + barWidth / 2 } ?? 0,
                width: plotWidth
            )
        }
        .onDisappear { fanHover = nil }
        .accessibilityElement()
        .accessibilityLabel(FanitoLocalization.string("Fans"))
    }

    /// 浮层写「2148 rpm · 20%」
    private static func fanTooltipValue(rpm: Double?, percent: Double?) -> String {
        [rpm.map { "\(PanelFormat.rpm($0)) rpm" }, percent.map(PanelFormat.percent)]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    // MARK: 悬停

    /// 盖在温度曲线上的感应层：竖线只在曲线区，浮层放在竖线旁边、不出绘图区
    private func temperatureHoverLayer(index: Int?, tooltip: @escaping (Int) -> ChartTooltip) -> some View {
        GeometryReader { proxy in
            let plotWidth = max(1, proxy.size.width - Self.axisWidth)
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        let fraction = min(1, max(0, location.x / plotWidth))
                        let binIndex = Int((fraction * CGFloat(Self.lineBinCount - 1)).rounded())
                        if hoveredTempIndex != binIndex { hoveredTempIndex = binIndex }
                    case .ended:
                        if hoveredTempIndex != nil { hoveredTempIndex = nil }
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let index {
                        let x = CGFloat(index) / CGFloat(Self.lineBinCount - 1) * plotWidth
                        // 竖线在左半边时浮层放右边，反之放左边
                        let onRight = x < plotWidth / 2
                        ZStack(alignment: .topLeading) {
                            Rectangle()
                                .fill(FanitoPalette.foregroundTertiary.opacity(0.7))
                                .frame(width: 1, height: Self.plotHeight)
                                .offset(x: x - 0.5, y: 3)
                            tooltip(index)
                                .frame(maxWidth: .infinity, alignment: onRight ? .leading : .trailing)
                                .padding(onRight ? .leading : .trailing, onRight ? x + 8 : proxy.size.width - x + 8)
                                .padding(.top, 4)
                        }
                        .allowsHitTesting(false)
                    }
                }
        }
        .onDisappear { hoveredTempIndex = nil }
    }

    private func temperatureTooltip(
        index: Int,
        lines: [(TemperatureSeries, [Double?])],
        start: Date,
        hasBattery: Bool
    ) -> ChartTooltip {
        let time = start.addingTimeInterval((Double(index) + 0.5) * range.rawValue / Double(Self.lineBinCount))
        let rows = lines.filter { $0.0 != .battery || hasBattery }.map { series, values in
            ChartTooltip.Row(
                name: series.title,
                value: values.indices.contains(index) ? values[index].map(PanelFormat.degrees) ?? "—" : "—"
            )
        }
        return ChartTooltip(title: ChartTooltip.time(time), rows: rows)
    }

    private func timeAxis(startLabel: String, middleLabel: String) -> some View {
        HStack {
            Text(startLabel)
            Spacer()
            Text(middleLabel)
            Spacer()
            Text(FanitoLocalization.string("Now"))
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(FanitoPalette.foregroundTertiary)
        .padding(.trailing, Self.axisWidth)
    }

    // MARK: 坐标与曲线

    private static func yPosition(_ value: Double, domain: ClosedRange<Double>, in plot: CGRect) -> CGFloat {
        let clamped = min(domain.upperBound, max(domain.lowerBound, value))
        let fraction = (clamped - domain.lowerBound) / (domain.upperBound - domain.lowerBound)
        return plot.maxY - CGFloat(fraction) * plot.height
    }

    /// 每一段用 Catmull-Rom 转成贝塞尔曲线，让折线更平滑
    private static func smoothPath(_ runs: [[CGPoint]]) -> Path {
        var path = Path()
        for run in runs {
            guard let first = run.first else { continue }
            path.move(to: first)
            guard run.count > 1 else {
                path.addLine(to: first)
                continue
            }
            for index in 0..<(run.count - 1) {
                let p0 = index > 0 ? run[index - 1] : run[index]
                let p1 = run[index]
                let p2 = run[index + 1]
                let p3 = index + 2 < run.count ? run[index + 2] : p2
                path.addCurve(
                    to: p2,
                    control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                    control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
                )
            }
        }
        return path
    }
}
