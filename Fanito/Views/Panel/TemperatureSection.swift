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

struct TemperatureSection: View {
    @EnvironmentObject private var monitor: SystemMonitor
    @State private var range = TemperatureRange.tenMinutes
    /// 选中段在各时间段之间滑动
    @Namespace private var rangeSelection
    /// 指针在温度曲线上的横向位置（0…1，占绘图区宽度）
    @State private var temperatureHover: CGFloat?
    /// 指针指着的风扇柱
    @State private var fanHover: Int?

    private static let axisWidth: CGFloat = 30
    private static let plotHeight: CGFloat = 88
    private static let fanColumnCount = 48
    private static let lineBinCount = 120

    var body: some View {
        let history = monitor.thermalHistory
        let end = history.last?.date ?? Date()
        let start = end.addingTimeInterval(-range.rawValue)
        let window = history.filter { $0.date >= start }
        let lines = TemperatureSeries.allCases.map { series in
            (series, Self.bin(window, start: start, window: range.rawValue, count: Self.lineBinCount, value: series.value))
        }
        let fans = Self.bin(window, start: start, window: range.rawValue, count: Self.fanColumnCount) { sample in
            sample.fanRPM.isEmpty ? nil : sample.fanRPM.reduce(0, +) / Double(sample.fanRPM.count)
        }
        // 柱高按百分比：用记录时按每台风扇自己的范围算好的值，和风扇卡片的绿条同一算法
        let fanPercents = Self.bin(window, start: start, window: range.rawValue, count: Self.fanColumnCount, value: \.fanPercent)
        let latest = history.last
        let hasBattery = history.contains { $0.battery != nil }

        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(FanitoLocalization.string("Temperature"))
                    .font(.system(size: 13, weight: .semibold))
                // 所选时段里各传感器的最高温，写法和下面的图例一样
                let peak = window.compactMap(\.peak).max()
                if let peak {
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

            legend(latest: latest, hasBattery: hasBattery)
                .padding(.top, 6)

            let hasTemperature = lines.contains { $0.1.contains { $0 != nil } }
            let hasFans = fanPercents.contains { $0 != nil }
            if window.isEmpty || (!hasTemperature && !hasFans) {
                Text(FanitoLocalization.string("Waiting for sensors"))
                    .font(.system(size: 11))
                    .foregroundStyle(FanitoPalette.foregroundTertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: Self.plotHeight + 6 + 8 + 46)
            } else {
                // 温度曲线和风扇柱各自感应悬停，各出各的浮层
                if hasTemperature {
                    // 指到没数据的空档（睡眠、Fanito 没开）时不出竖线和浮层
                    let hoverIndex = temperatureHover
                        .map { Int(($0 * CGFloat(Self.lineBinCount - 1)).rounded()) }
                        .flatMap { index in lines.contains { $0.1[index] != nil } ? index : nil }
                    temperaturePlot(lines, hoverIndex: hoverIndex)
                        .frame(height: Self.plotHeight + 6)
                        .overlay {
                            temperatureHoverLayer(index: hoverIndex) { index in
                                temperatureTooltip(index: index, lines: lines, start: start, hasBattery: hasBattery)
                            }
                        }
                        .padding(.top, 2)
                } else {
                    // 没有温度读数时不画默认刻度的空图
                    Text(FanitoLocalization.string("Waiting for temperature readings"))
                        .font(.system(size: 11))
                        .foregroundStyle(FanitoPalette.foregroundTertiary)
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.plotHeight + 6)
                        .padding(.top, 2)
                }
                if hasFans {
                    fanPlot(fanPercents, rpms: fans, start: start)
                        .frame(height: 26)
                        .padding(.top, 8)
                }
                timeAxis(start: start, end: end)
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

    private func temperaturePlot(_ lines: [(TemperatureSeries, [Double?])], hoverIndex: Int?) -> some View {
        let values = lines.flatMap { $0.1.compactMap { $0 } }
        let domain = Self.domain(for: values)
        let ticks = Self.ticks(in: domain)
        return GeometryReader { proxy in
            let plot = CGRect(
                x: 0,
                y: 3,
                width: max(1, proxy.size.width - Self.axisWidth),
                height: Self.plotHeight
            )
            ZStack(alignment: .topLeading) {
                ForEach(ticks, id: \.self) { tick in
                    let y = Self.yPosition(tick, domain: domain, in: plot)
                    Path { path in
                        path.move(to: CGPoint(x: plot.minX, y: y))
                        path.addLine(to: CGPoint(x: plot.maxX, y: y))
                    }
                    .stroke(FanitoPalette.line, lineWidth: 1)
                    Text(PanelFormat.degrees(tick))
                        .font(.system(size: 10).monospacedDigit())
                        .foregroundStyle(FanitoPalette.foregroundTertiary)
                        .lineLimit(1)
                        .frame(width: Self.axisWidth - 4, alignment: .leading)
                        .position(x: plot.maxX + 4 + (Self.axisWidth - 4) / 2, y: y)
                }
                // 先画淡的，CPU 最后画在最上面
                ForEach(lines.reversed(), id: \.0) { series, values in
                    Self.smoothPath(points(values, domain: domain, in: plot))
                        .stroke(series.color, style: series.style)
                }
                if let last = lines[0].1.last, let value = last {
                    Circle()
                        .fill(TemperatureSeries.cpu.color)
                        .frame(width: 6, height: 6)
                        .position(x: plot.maxX, y: Self.yPosition(value, domain: domain, in: plot))
                }
                // 悬停处每条线上打一个点
                if let hoverIndex {
                    let x = plot.minX + CGFloat(hoverIndex) / CGFloat(Self.lineBinCount - 1) * plot.width
                    ForEach(lines, id: \.0) { series, values in
                        if values.indices.contains(hoverIndex), let value = values[hoverIndex] {
                            Circle()
                                .fill(series.color)
                                .frame(width: 6, height: 6)
                                .position(x: x, y: Self.yPosition(value, domain: domain, in: plot))
                        }
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(FanitoLocalization.string("Temperature"))
    }

    /// 把一条序列拆成连续的点段；缺得太久（睡眠、重启）就断开
    private func points(_ values: [Double?], domain: ClosedRange<Double>, in plot: CGRect) -> [[CGPoint]] {
        var runs: [[CGPoint]] = []
        var current: [CGPoint] = []
        var lastIndex: Int?
        for (index, value) in values.enumerated() {
            guard let value else { continue }
            if let lastIndex, index - lastIndex > 3, !current.isEmpty {
                runs.append(current)
                current = []
            }
            let x = plot.minX + CGFloat(index) / CGFloat(max(1, values.count - 1)) * plot.width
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
                ForEach(Array(values.enumerated()), id: \.offset) { index, value in
                    if let value {
                        let fraction = min(1, max(0, value / 100))
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            // 悬停时指着的那根全亮，其余压暗，柱子都接近满高时也分得出
                            .fill(FanitoPalette.foreground.opacity(
                                index == hoverIndex ? 1 : (0.2 + 0.72 * fraction) * (hoverIndex == nil ? 1 : 0.45)
                            ))
                            .frame(width: barWidth, height: max(2, fraction * proxy.size.height))
                            .position(
                                x: CGFloat(index) * (barWidth + gap) + barWidth / 2,
                                y: proxy.size.height - max(2, fraction * proxy.size.height) / 2
                            )
                            .allowsHitTesting(false)
                    }
                }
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
                    case .active(let location): temperatureHover = min(1, max(0, location.x / plotWidth))
                    case .ended: temperatureHover = nil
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
        .onDisappear { temperatureHover = nil }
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

    private func timeAxis(start: Date, end: Date) -> some View {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "H:mm"
        let middle = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
        return HStack {
            Text(formatter.string(from: start))
            Spacer()
            Text(formatter.string(from: middle))
            Spacer()
            Text(FanitoLocalization.string("Now"))
        }
        .font(.system(size: 10).monospacedDigit())
        .foregroundStyle(FanitoPalette.foregroundTertiary)
        .padding(.trailing, Self.axisWidth)
    }

    // MARK: 数据与坐标

    /// 把历史点按时间分成 count 个桶，桶内取平均；没有数据的桶是 nil
    private static func bin(
        _ samples: [SystemMonitor.ThermalSample],
        start: Date,
        window: TimeInterval,
        count: Int,
        value: (SystemMonitor.ThermalSample) -> Double?
    ) -> [Double?] {
        var sums = [Double](repeating: 0, count: count)
        var counts = [Int](repeating: 0, count: count)
        for sample in samples {
            guard let reading = value(sample), reading.isFinite else { continue }
            let fraction = sample.date.timeIntervalSince(start) / window
            let index = min(count - 1, max(0, Int(fraction * Double(count))))
            sums[index] += reading
            counts[index] += 1
        }
        return (0..<count).map { counts[$0] > 0 ? sums[$0] / Double(counts[$0]) : nil }
    }

    /// 纵轴按数据取整到 5 度，至少 20 度跨度，免得小波动被拉成大起伏
    private static func domain(for values: [Double]) -> ClosedRange<Double> {
        guard let low = values.min(), let high = values.max() else { return 30...70 }
        var lower = (low - 2) / 5
        lower = lower.rounded(.down) * 5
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
