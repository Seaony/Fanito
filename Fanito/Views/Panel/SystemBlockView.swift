import SwiftUI

/// 系统区里的一个块：标题行带当前数值，下面一张小图；不展开，可拖动排序
struct SystemBlockView: View {
    let id: SystemBlockID
    /// 订阅数据变化：每次采样块都跟着重画，不然父视图传进来的是同一个对象，会被当成没变而跳过
    @ObservedObject var monitor: SystemMonitor
    var isGhost = false
    var isLifted = false
    @State private var isHovered = false

    private static let numberFont = Font.system(size: 12, weight: .semibold).monospacedDigit()
    private static let unitFont = Font.system(size: 11)
    private static let plainFont = Font.system(size: 12, weight: .semibold)

    private var snapshot: SystemSnapshot { monitor.snapshot }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 12, style: .continuous) }

    var body: some View {
        styled
            .shadow(color: .black.opacity(isLifted ? 0.3 : 0), radius: 14, y: 8)
            .contentShape(shape)
            .onHover { isHovered = $0 }
            .fanitoCursor(isLifted ? .closedHand : .openHand)
            .accessibilityElement(children: .combine)
    }

    private var inner: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // 同一行的块等高，图沉到底部，和旁边块的图底边对齐
            Spacer(minLength: 8)
            graphic
        }
        .padding(EdgeInsets(top: 10, leading: 12, bottom: 11, trailing: 12))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// 平时没有底，悬停时淡淡亮一下；拖起来时近乎不透明；原位留虚线空位
    @ViewBuilder
    private var styled: some View {
        if isLifted {
            inner
                .background(shape.fill(PanelCellFill()))
                .overlay(shape.strokeBorder(FanitoPalette.panelLine, lineWidth: 0.5))
        } else if isGhost {
            inner
                .opacity(0)
                .overlay(
                    shape.strokeBorder(
                        FanitoPalette.foreground.opacity(0.28),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                )
        } else {
            inner.background {
                shape
                    .fill(FanitoPalette.foreground.opacity(isHovered ? 0.05 : 0))
                    .fanitoAnimation(FanitoMotion.press, value: isHovered)
            }
        }
    }

    // MARK: 标题行

    /// 一行：图标、名字、右边当前数值；悬停时图标不变。
    /// 数值太长放不下时（网络上下行都很快）只留图标、不写名字
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(showsTitle: true)
            headerRow(showsTitle: false)
        }
    }

    private func headerRow(showsTitle: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: id.symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(FanitoPalette.foregroundTertiary)
                .frame(width: 14)
            if showsTitle {
                // 名字和图标同色，不加亮
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(FanitoPalette.foregroundTertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            value
        }
    }

    private var title: String {
        switch id {
        case .cpu: "CPU"
        case .memory: FanitoLocalization.string("Memory")
        case .gpu: "GPU"
        case .network: FanitoLocalization.string("Network")
        case .storage: FanitoLocalization.string("Storage")
        case .power: FanitoLocalization.string("Power")
        }
    }

    @ViewBuilder
    private var value: some View {
        switch id {
        case .cpu:
            metric(PanelFormat.percent(snapshot.cpu.total), change: snapshot.cpu.total,
                   help: "Total CPU time currently used across all cores.")
        case .memory:
            // 内存压力偏高时数值变红
            let memory = snapshot.memory
            let pressured = memory.pressure == .warning || memory.pressure == .critical
            metric("\(PanelFormat.capacity(Int64(clamping: memory.usedBytes), style: .memory)) / \(PanelFormat.capacity(Int64(clamping: memory.totalBytes), style: .memory))",
                   change: memory.usedBytes,
                   help: "Used and total physical memory.",
                   color: pressured ? FanitoPalette.red : FanitoPalette.foreground,
                   unitColor: pressured ? FanitoPalette.red.opacity(0.7) : FanitoPalette.foregroundSecondary)
        case .gpu:
            metric(snapshot.gpu.utilizationPercent.map(PanelFormat.percent) ?? "—", change: snapshot.gpu.utilizationPercent,
                   help: "Current overall GPU utilization reported by macOS.")
        case .network:
            // 下载、上传都写；箭头和单位一样浅一档
            HStack(spacing: 6) {
                rate("arrow.down", snapshot.network.downloadBytesPerSecond)
                rate("arrow.up", snapshot.network.uploadBytesPerSecond)
            }
            .help(FanitoLocalization.string("Current network download and upload rates."))
        case .storage:
            if let volume = startupVolume {
                metric("\(PanelFormat.capacity(volume.usedBytes)) / \(PanelFormat.capacity(volume.totalBytes))",
                       change: volume.usedBytes,
                       help: FanitoLocalization.format("Used and total space on %@.", volume.mountPath))
            } else {
                metric("—", change: 0, help: "No mounted volumes")
            }
        case .power:
            HStack(spacing: 2) {
                if snapshot.power.isExternalPowerConnected {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 8))
                        .foregroundStyle(FanitoPalette.foregroundTertiary)
                }
                metric(snapshot.power.batteryPercent.map(PanelFormat.percent) ?? FanitoLocalization.string("No Battery"),
                       change: snapshot.power.batteryPercent,
                       help: "Current battery charge level. “No Battery” is shown on desktop Macs.")
            }
        }
    }

    private func rate(_ symbol: String, _ bytesPerSecond: Double) -> some View {
        HStack(spacing: 1) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(FanitoPalette.foregroundSecondary)
            Self.valueText(PanelFormat.rate(bytesPerSecond), color: FanitoPalette.foreground,
                           unitColor: FanitoPalette.foregroundSecondary)
                .fanitoNumericTransition(bytesPerSecond)
        }
    }

    private func metric<V: Equatable>(
        _ text: String,
        change: V,
        help: String,
        color: Color = FanitoPalette.foreground,
        unitColor: Color = FanitoPalette.foregroundSecondary
    ) -> some View {
        Self.valueText(text, color: color, unitColor: unitColor)
            .fanitoNumericTransition(change)
            .help(FanitoLocalization.string(help))
    }

    /// 数字 12pt 半粗；单位、斜杠这些小一号、浅一档。没有数字的（如「无电池」）整段按数字的样式写
    private static func valueText(_ text: String, color: Color, unitColor: Color) -> some View {
        var styled = AttributedString()
        if text.contains(where: \.isNumber) {
            var run = "", runIsNumber = false
            func flush() {
                guard !run.isEmpty else { return }
                var part = AttributedString(run)
                part.font = runIsNumber ? numberFont : unitFont
                part.foregroundColor = runIsNumber ? color : unitColor
                styled += part
                run = ""
            }
            for character in text {
                let isNumber = character.isNumber || character == "." || character == ","
                if isNumber != runIsNumber { flush() }
                run.append(character)
                runIsNumber = isNumber
            }
            flush()
        } else {
            styled = AttributedString(text)
            styled.font = plainFont
            styled.foregroundColor = color
        }
        return Text(styled).lineLimit(1)
    }

    private var startupVolume: VolumeUsage? {
        snapshot.volumes.first { $0.mountPath == "/" } ?? snapshot.volumes.first
    }

    // MARK: 小图（独立子视图隔离悬停状态，避免悬停移动重绘标题行与整块）

    @ViewBuilder
    private var graphic: some View {
        switch id {
        case .cpu:
            CoreBarsGraphic(loads: snapshot.cpu.perCore, efficiencyCores: snapshot.host.efficiencyCores)
        case .memory:
            MemoryCellsGraphic(memory: snapshot.memory)
        case .gpu:
            HistorySparkline(
                series: [HistorySeries(name: "GPU", values: monitor.gpuHistory, showsFill: true, format: PanelFormat.percent)],
                dates: monitor.gpuHistoryDates,
                slides: monitor.isPanelVisible
            )
            .frame(height: 24)
        case .network:
            NetworkLightsGraphic(
                dates: monitor.recentHistoryDates,
                downloads: monitor.downloadHistory,
                uploads: monitor.uploadHistory,
                isVisible: monitor.isPanelVisible
            )
        case .storage:
            DiskActivityGraphic(
                dates: monitor.recentHistoryDates,
                reads: monitor.diskReadHistory,
                writes: monitor.diskWriteHistory,
                isVisible: monitor.isPanelVisible
            )
        case .power:
            PowerFlowBlockGraphic(power: snapshot.power, isVisible: monitor.isPanelVisible)
        }
    }
}

// MARK: - CPU 核心柱（独立子视图隔离悬停 + GPU scaleEffect 零嵌套 GeometryReader，保留 0.24s 数据动画）

private struct CoreBarsGraphic: View {
    let loads: [Double]
    let efficiencyCores: [Int]
    @State private var hoveredIndex: Int?

    private struct CoreBar {
        enum Kind { case performance, efficiency, plain }
        let kind: Kind
        let number: Int
        let load: Double
    }

    var body: some View {
        let efficiency = Set(efficiencyCores)
        let performance = loads.indices.filter { !efficiency.contains($0) }
        let efficient = loads.indices.filter { efficiency.contains($0) }
        let grouped = !performance.isEmpty && !efficient.isEmpty
        var bars: [CoreBar] = []
        bars.reserveCapacity(loads.count)
        for (offset, coreIdx) in performance.enumerated() {
            bars.append(CoreBar(kind: grouped ? .performance : .plain, number: offset + 1, load: loads[coreIdx]))
        }
        for (offset, coreIdx) in efficient.enumerated() {
            bars.append(CoreBar(kind: grouped ? .efficiency : .plain, number: offset + 1, load: loads[coreIdx]))
        }
        let perfCount = performance.count

        return GeometryReader { proxy in
            let extraGap: CGFloat = grouped ? 3 : 0
            let barWidth = max(1, (proxy.size.width - CGFloat(max(0, bars.count - 1)) * 2 - extraGap)
                / CGFloat(max(1, bars.count)))
            let barX: (Int) -> CGFloat = { index in
                CGFloat(index) * (barWidth + 2) + (grouped && index >= perfCount ? extraGap : 0)
            }
            let validHover = hoveredIndex.flatMap { bars.indices.contains($0) ? $0 : nil }

            HStack(spacing: 0) {
                ForEach(bars.indices, id: \.self) { index in
                    let load = bars[index].load
                    let highlighted = index == validHover
                    let dimmed = validHover != nil && !highlighted
                    let fraction = min(1, max(0, load / 100))
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(highlighted ? FanitoPalette.foreground.opacity(0.32) : FanitoPalette.track)
                        .overlay {
                            Rectangle()
                                .fill(FanitoPalette.foreground.opacity(highlighted ? 1 : (0.35 + load / 140) * (dimmed ? 0.45 : 1)))
                                .scaleEffect(x: 1, y: fraction, anchor: .bottom)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
                        .frame(width: barWidth)
                        .padding(.leading, index == 0 ? 0 : 2 + (grouped && index == perfCount ? extraGap : 0))
                }
                Spacer(minLength: 0)
            }
            .fanitoAnimation(FanitoMotion.data, value: loads)
            .chartTooltip(
                validHover.map { coreTooltip(bars[$0]) },
                at: validHover.map { barX($0) + barWidth / 2 } ?? 0,
                width: proxy.size.width
            )
            .overlay {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let nearest = bars.indices.min {
                                abs(barX($0) + barWidth / 2 - location.x) < abs(barX($1) + barWidth / 2 - location.x)
                            }
                            if hoveredIndex != nearest { hoveredIndex = nearest }
                        case .ended:
                            if hoveredIndex != nil { hoveredIndex = nil }
                        }
                    }
            }
        }
        .onDisappear { hoveredIndex = nil }
        .frame(height: 24)
    }

    private func coreTooltip(_ bar: CoreBar) -> ChartTooltip {
        let name = switch bar.kind {
        case .performance: FanitoLocalization.format("Performance core %d", bar.number)
        case .efficiency: FanitoLocalization.format("Efficiency core %d", bar.number)
        case .plain: FanitoLocalization.format("Core %@", String(bar.number))
        }
        return ChartTooltip(rows: [.init(name: name, value: PanelFormat.percent(bar.load))])
    }
}

// MARK: - 内存方格阵（独立子视图隔离悬停，保留 0.24s 颜色过渡动画）

struct MemoryCellsGraphic: View {
    let memory: MemoryUsage
    @State private var hoveredCell: Int?

    private static let columns = 16
    private static let gap: CGFloat = 2
    private static let opacities: [Double] = [0.85, 0.5, 0.28]

    static func cellIndex(at location: CGPoint, in size: CGSize) -> Int {
        let column = min(columns - 1, max(0, Int(location.x * CGFloat(columns) / (size.width + gap))))
        return column * 2 + (location.y < size.height / 2 ? 0 : 1)
    }

    var body: some View {
        let total = Double(max(1, memory.totalBytes))
        let wired = memory.wiredBytes
        let compressed = memory.compressedBytes
        let apps = memory.usedBytes > wired + compressed ? memory.usedBytes - wired - compressed : 0
        let end0 = Int((Double(apps) / total * Double(Self.columns * 2)).rounded())
        let end1 = Int((Double(apps + wired) / total * Double(Self.columns * 2)).rounded())
        let end2 = Int((Double(apps + wired + compressed) / total * Double(Self.columns * 2)).rounded())
        let kindOf: (Int) -> Int? = { cell in
            if cell < end0 { return 0 }
            if cell < end1 { return 1 }
            if cell < end2 { return 2 }
            return nil
        }

        return GeometryReader { proxy in
            let gap = Self.gap
            let cellWidth = (proxy.size.width - gap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
            let hoveredKind = hoveredCell.flatMap(kindOf)

            HStack(spacing: gap) {
                ForEach(0..<Self.columns, id: \.self) { column in
                    VStack(spacing: gap) {
                        ForEach(0..<2, id: \.self) { row in
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(kindOf(column * 2 + row).map {
                                    FanitoPalette.foreground.opacity(min(1, Self.opacities[$0] + ($0 == hoveredKind ? 0.15 : 0)))
                                } ?? FanitoPalette.track)
                        }
                    }
                }
            }
            .fanitoAnimation(FanitoMotion.data, value: memory.usedBytes)
            .chartTooltip(hoveredCell == nil ? nil : ChartTooltip(
                title: FanitoLocalization.format("%@ of %@ used", PanelFormat.bytes(memory.usedBytes), PanelFormat.bytes(memory.totalBytes)),
                rows: [
                    .init(name: FanitoLocalization.string("App memory"), value: PanelFormat.bytes(apps), isEmphasized: hoveredKind == 0),
                    .init(name: FanitoLocalization.string("Wired memory"), value: PanelFormat.bytes(wired), isEmphasized: hoveredKind == 1),
                    .init(name: FanitoLocalization.string("Compressed"), value: PanelFormat.bytes(compressed), isEmphasized: hoveredKind == 2),
                ]
            ), at: hoveredCell.map { CGFloat($0 / 2) * (cellWidth + gap) + cellWidth / 2 } ?? 0, width: proxy.size.width)
            .overlay {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let cell = Self.cellIndex(at: location, in: proxy.size)
                            if hoveredCell != cell { hoveredCell = cell }
                        case .ended:
                            if hoveredCell != nil { hoveredCell = nil }
                        }
                    }
            }
        }
        .onDisappear { hoveredCell = nil }
        .frame(height: 24)
    }
}

// MARK: - 磁盘读写柱（单个 Canvas 替代 60 个 RoundedRectangle）

private struct DiskActivityGraphic: View {
    let dates: [Date]
    let reads: [Double]
    let writes: [Double]
    let isVisible: Bool
    @State private var hoveredSlot: Int?

    private static let slots = 30

    var body: some View {
        let totalCount = min(dates.count, reads.count, writes.count)
        let startIdx = max(0, totalCount - Self.slots)
        let count = totalCount - startIdx
        let first = Self.slots - count
        var top = 1_000_000.0
        for i in startIdx..<totalCount {
            if reads[i] > top { top = reads[i] }
            if writes[i] > top { top = writes[i] }
        }
        let slideDates = count > 0 ? Array(dates[startIdx..<totalCount]) : []

        return GeometryReader { proxy in
            let slot = proxy.size.width / CGFloat(Self.slots)
            let barWidth = max(1, slot - 1.6)
            let middle: CGFloat = 13
            let hovered = hoveredSlot.flatMap { (0..<count).contains($0) ? $0 : nil }

            Canvas { context, size in
                let downSpace = size.height - middle - 1
                for index in 0..<count {
                    let src = startIdx + index
                    let lit = index == hovered
                    let dim = hovered != nil && !lit ? 0.45 : 1.0
                    let up = max(1, CGFloat(reads[src] / top) * (middle - 1))
                    let down = max(1, CGFloat(writes[src] / top) * downSpace)
                    let x = CGFloat(first + index) * slot
                    context.fill(
                        Path(roundedRect: CGRect(x: x, y: middle - up, width: barWidth, height: up), cornerRadius: 1, style: .continuous),
                        with: .color(FanitoPalette.foreground.opacity(lit ? 1 : 0.72 * dim))
                    )
                    context.fill(
                        Path(roundedRect: CGRect(x: x, y: middle + 1, width: barWidth, height: down), cornerRadius: 1, style: .continuous),
                        with: .color(FanitoPalette.foreground.opacity(lit ? 0.6 : 0.32 * dim))
                    )
                }
            }
            .historySlide(dates: slideDates, step: slot, isActive: isVisible && hovered == nil)
            .chartTooltip(hovered.map { index in
                let src = startIdx + index
                return ChartTooltip(title: ChartTooltip.time(dates[src]), rows: [
                    .init(name: FanitoLocalization.string("Read"), value: PanelFormat.rate(reads[src])),
                    .init(name: FanitoLocalization.string("Write"), value: PanelFormat.rate(writes[src])),
                ])
            }, at: hovered.map { CGFloat(first + $0) * slot + barWidth / 2 } ?? 0, width: proxy.size.width)
            .overlay {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let index = Int(location.x / slot) - first
                            let resolved = (0..<count).contains(index) ? index : nil
                            if hoveredSlot != resolved { hoveredSlot = resolved }
                        case .ended:
                            if hoveredSlot != nil { hoveredSlot = nil }
                        }
                    }
            }
        }
        .onDisappear { hoveredSlot = nil }
        .frame(height: 24)
    }
}

// MARK: - 网络指示灯（单个 Canvas 替代 60 个 Circle）

private struct NetworkLightsGraphic: View {
    let dates: [Date]
    let downloads: [Double]
    let uploads: [Double]
    let isVisible: Bool
    @State private var hoveredSlot: Int?

    private static let slots = 30
    private static let invLogRange = 1.0 / log10(50_000.0)

    var body: some View {
        let totalCount = min(dates.count, downloads.count, uploads.count)
        let startIdx = max(0, totalCount - Self.slots)
        let count = totalCount - startIdx
        let first = Self.slots - count
        let slideDates = count > 0 ? Array(dates[startIdx..<totalCount]) : []

        return GeometryReader { proxy in
            let slot = proxy.size.width / CGFloat(Self.slots)
            let hovered = hoveredSlot.flatMap { (0..<count).contains($0) ? $0 : nil }

            Canvas { context, _ in
                for column in 0..<Self.slots {
                    let index = column - first
                    let lit = index == hovered
                    let dim = hovered != nil && !lit ? 0.45 : 1.0
                    let cx = (CGFloat(column) + 0.5) * slot
                    for row in 0..<2 {
                        let rate = index >= 0 ? (row == 0 ? downloads[startIdx + index] : uploads[startIdx + index]) : 0
                        let base = row == 0 ? 0.75 : 0.55
                        let color: Color
                        if rate < 1_000 {
                            color = lit ? FanitoPalette.foreground.opacity(0.32) : FanitoPalette.track
                        } else {
                            let level = min(1, log10(rate / 1_000) * Self.invLogRange)
                            color = FanitoPalette.foreground.opacity(lit ? 1 : (0.25 + base * level) * dim)
                        }
                        let cy: CGFloat = row == 0 ? 6 : 18
                        context.fill(
                            Path(ellipseIn: CGRect(x: cx - 2.25, y: cy - 2.25, width: 4.5, height: 4.5)),
                            with: .color(color)
                        )
                    }
                }
            }
            .historySlide(dates: slideDates, step: slot, isActive: isVisible && hovered == nil)
            .chartTooltip(hovered.map { index in
                let src = startIdx + index
                return ChartTooltip(title: ChartTooltip.time(dates[src]), rows: [
                    .init(name: FanitoLocalization.string("Download"), value: PanelFormat.rate(downloads[src])),
                    .init(name: FanitoLocalization.string("Upload"), value: PanelFormat.rate(uploads[src])),
                ])
            }, at: hovered.map { (CGFloat(first + $0) + 0.5) * slot } ?? 0, width: proxy.size.width)
            .overlay {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            let index = Int(location.x / slot) - first
                            let resolved = (0..<count).contains(index) ? index : nil
                            if hoveredSlot != resolved { hoveredSlot = resolved }
                        case .ended:
                            if hoveredSlot != nil { hoveredSlot = nil }
                        }
                    }
            }
        }
        .onDisappear { hoveredSlot = nil }
        .frame(height: 24)
    }
}

// MARK: - 功率流向（隔离悬停段 0/1/2）

private struct PowerFlowBlockGraphic: View {
    let power: PowerUsage
    let isVisible: Bool
    @State private var hoveredPart: Int?

    var body: some View {
        let hasBattery = power.batteryPercent != nil
        let plugged = power.isExternalPowerConnected
        let battery = power.batteryWatts ?? 0
        let charging = battery > 0.5
        let draining = battery < -0.5
        let wire = FanitoPalette.foreground.opacity(0.45)
        let spark = FanitoPalette.foreground.opacity(0.95)
        let iconColor = { (active: Bool) in active ? FanitoPalette.foregroundSecondary : FanitoPalette.foregroundQuaternary }
        let textColor = { (active: Bool, lit: Bool) in lit ? FanitoPalette.foreground : iconColor(active) }
        let parts = hasBattery ? 3 : 2

        return GeometryReader { proxy in
            var nodes: [PowerFlowGraphic.Node] = [
                .init(symbol: "powerplug.fill", symbolSize: 10,
                      text: hasBattery ? (plugged ? Self.watts(power.adapterInputWatts) : "—") : nil,
                      iconColor: iconColor(plugged), textColor: textColor(plugged, hoveredPart == 0)),
                .init(symbol: hasBattery ? "laptopcomputer" : "desktopcomputer", symbolSize: 11,
                      text: Self.watts(power.systemLoadWatts),
                      iconColor: FanitoPalette.foreground, textColor: FanitoPalette.foreground, isMain: true),
            ]
            var links: [PowerFlowGraphic.Link] = [.init(direction: plugged ? 1 : 0, color: wire, pulse: spark)]
            if hasBattery {
                nodes.append(.init(
                    symbol: "battery.75percent", symbolSize: 10,
                    text: (charging ? "+" : "") + Self.watts(abs(battery)),
                    iconColor: iconColor(charging || draining),
                    textColor: charging ? FanitoPalette.green : plugged && draining ? FanitoPalette.red
                        : textColor(charging || draining, hoveredPart == 2)
                ))
                links.append(.init(direction: charging ? 1 : draining ? -1 : 0,
                                   color: charging ? FanitoPalette.green : wire,
                                   pulse: charging ? FanitoPalette.green : spark))
            }
            let tooltipX = hoveredPart.map { (CGFloat($0) + 0.5) / CGFloat(parts) * proxy.size.width } ?? 0
            return PowerFlowGraphic(nodes: nodes, links: links, isVisible: isVisible)
                .chartTooltip(hoveredPart.map { powerTooltip(power, emphasized: $0) }, at: tooltipX, width: proxy.size.width)
                .overlay {
                    Color.clear
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let location):
                                let part = min(parts - 1, max(0, Int(location.x / max(1, proxy.size.width) * CGFloat(parts))))
                                if hoveredPart != part { hoveredPart = part }
                            case .ended:
                                if hoveredPart != nil { hoveredPart = nil }
                            }
                        }
                }
        }
        .onDisappear { hoveredPart = nil }
        .frame(height: 24)
    }

    private static func watts(_ value: Double?) -> String {
        value.map { String(format: "%.0f W", $0) } ?? "—"
    }

    /// 浮层：充电状态、插头 / 整机 / 电池各多少瓦、电量、剩余时间、循环次数；指到的那段加亮
    private func powerTooltip(_ power: PowerUsage, emphasized: Int) -> ChartTooltip {
        let draw = ChartTooltip.Row(name: FanitoLocalization.string("Power draw"), value: Self.watts(power.systemLoadWatts),
                                    isEmphasized: emphasized == 1)
        guard let percent = power.batteryPercent else {
            return ChartTooltip(rows: [draw])
        }
        let status = if power.isCharging {
            "Charging"
        } else if power.isExternalPowerConnected {
            percent >= 99 ? "Fully charged" : "Not charging"
        } else {
            "On battery"
        }
        var rows: [ChartTooltip.Row] = []
        if power.isExternalPowerConnected {
            rows.append(.init(name: FanitoLocalization.string("Power adapter"), value: Self.watts(power.adapterInputWatts),
                              isEmphasized: emphasized == 0))
        }
        rows.append(draw)
        if let battery = power.batteryWatts {
            rows.append(.init(name: FanitoLocalization.string("Battery"),
                              value: (battery > 0.5 ? "+" : battery < -0.5 ? "-" : "") + Self.watts(abs(battery)),
                              isEmphasized: emphasized == 2))
        }
        rows.append(.init(name: FanitoLocalization.string("Charge"), value: PanelFormat.percent(percent)))
        if !power.isExternalPowerConnected, let minutes = power.timeRemainingMinutes {
            rows.append(.init(name: FanitoLocalization.string("Time remaining"),
                              value: FanitoLocalization.format("%d h %d min", minutes / 60, minutes % 60)))
        }
        if let cycles = power.cycleCount {
            rows.append(.init(name: FanitoLocalization.string("Cycle count"), value: String(cycles)))
        }
        return ChartTooltip(title: FanitoLocalization.string(status), rows: rows)
    }
}
