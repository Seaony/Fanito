import SwiftUI

/// 系统区里的一个块：标题行带当前数值，下面一张小图；不展开，可拖动排序
struct SystemBlockView: View {
    let id: SystemBlockID
    /// 订阅数据变化：每次采样块都跟着重画，不然父视图传进来的是同一个对象，会被当成没变而跳过
    @ObservedObject var monitor: SystemMonitor
    var isGhost = false
    var isLifted = false
    @State private var isHovered = false
    /// 指针在小图上的横坐标，柱和条据此加亮并显示浮层
    @State private var hoverX: CGFloat?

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
                part.font = runIsNumber ? .system(size: 12, weight: .semibold).monospacedDigit() : .system(size: 11)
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
            styled.font = .system(size: 12, weight: .semibold)
            styled.foregroundColor = color
        }
        return Text(styled).lineLimit(1)
    }

    private var startupVolume: VolumeUsage? {
        snapshot.volumes.first { $0.mountPath == "/" } ?? snapshot.volumes.first
    }

    // MARK: 小图

    @ViewBuilder
    private var graphic: some View {
        switch id {
        case .cpu:
            coreBars
        case .memory:
            memoryCells
        case .gpu:
            HistorySparkline(
                series: [HistorySeries(name: "GPU", values: monitor.gpuHistory, showsFill: true, format: PanelFormat.percent)],
                dates: monitor.gpuHistoryDates,
                slides: monitor.isPanelVisible
            )
            .frame(height: 24)
        case .network:
            networkLights
        case .storage:
            diskActivityBars
        case .power:
            powerFlow
        }
    }

    /// 记录指针横坐标，小图据此加亮并显示浮层
    private func hoverTracked<Content: View>(_ content: Content) -> some View {
        content.overlay {
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location): hoverX = location.x
                    case .ended: hoverX = nil
                    }
                }
        }
        .onDisappear { hoverX = nil }
    }

    /// 每核小柱：左边性能核、右边能效核，两组之间留空；没有分组信息（Intel）时就是一组。悬停的那根加亮
    private var coreBars: some View {
        let loads = snapshot.cpu.perCore
        let efficiency = Set(snapshot.host.efficiencyCores)
        let performance = loads.indices.filter { !efficiency.contains($0) }
        let efficient = loads.indices.filter { efficiency.contains($0) }
        let grouped = !performance.isEmpty && !efficient.isEmpty
        let bars = performance.enumerated().map {
            CoreBar(kind: grouped ? .performance : .plain, number: $0.offset + 1, load: loads[$0.element])
        } + efficient.enumerated().map {
            CoreBar(kind: grouped ? .efficiency : .plain, number: $0.offset + 1, load: loads[$0.element])
        }
        return hoverTracked(GeometryReader { proxy in
            // 柱间 2pt，两组之间 5pt
            let extraGap: CGFloat = grouped ? 3 : 0
            let barWidth = max(1, (proxy.size.width - CGFloat(max(0, bars.count - 1)) * 2 - extraGap)
                / CGFloat(max(1, bars.count)))
            let centerX = { (index: Int) -> CGFloat in
                CGFloat(index) * (barWidth + 2) + (grouped && index >= performance.count ? extraGap : 0) + barWidth / 2
            }
            let hovered = hoverX.flatMap { x in bars.indices.min { abs(centerX($0) - x) < abs(centerX($1) - x) } }
            HStack(spacing: 0) {
                ForEach(bars.indices, id: \.self) { index in
                    coreBar(bars[index].load, highlighted: index == hovered, dimmed: hovered != nil && index != hovered)
                        .frame(width: barWidth)
                        .padding(.leading, index == 0 ? 0 : 2 + (grouped && index == performance.count ? extraGap : 0))
                }
                Spacer(minLength: 0)
            }
            .fanitoAnimation(FanitoMotion.data, value: loads)
            .chartTooltip(hovered.map { coreTooltip(bars[$0]) }, at: hovered.map(centerX) ?? 0, width: proxy.size.width)
        })
        .frame(height: 24)
    }

    private struct CoreBar {
        enum Kind { case performance, efficiency, plain }
        let kind: Kind
        /// 组内从 1 开始的编号
        let number: Int
        let load: Double
    }

    /// 悬停时指着的那根全亮，其余压暗
    private func coreBar(_ load: Double, highlighted: Bool, dimmed: Bool) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(highlighted ? FanitoPalette.foreground.opacity(0.32) : FanitoPalette.track)
            .overlay(alignment: .bottom) {
                GeometryReader { proxy in
                    Rectangle()
                        .fill(FanitoPalette.foreground.opacity(highlighted ? 1 : (0.35 + load / 140) * (dimmed ? 0.45 : 1)))
                        .frame(height: proxy.size.height * min(1, max(0, load / 100)))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
    }

    private func coreTooltip(_ bar: CoreBar) -> ChartTooltip {
        let name = switch bar.kind {
        case .performance: FanitoLocalization.format("Performance core %d", bar.number)
        case .efficiency: FanitoLocalization.format("Efficiency core %d", bar.number)
        case .plain: FanitoLocalization.format("Core %@", String(bar.number))
        }
        return ChartTooltip(rows: [.init(name: name, value: PanelFormat.percent(bar.load))])
    }

    /// 内存方格阵：32 格、每格是总内存的 1/32，从左往右按列填应用、固定、压缩；悬停指到哪一类就加亮那一类
    private var memoryCells: some View {
        let memory = snapshot.memory
        let total = Double(max(1, memory.totalBytes))
        let wired = memory.wiredBytes
        let compressed = memory.compressedBytes
        let apps = memory.usedBytes > wired + compressed ? memory.usedBytes - wired - compressed : 0
        let columns = 16
        // 三类各自累计到第几格，四舍五入到整格
        let ends = [apps, apps + wired, apps + wired + compressed].map {
            Int((Double($0) / total * Double(columns * 2)).rounded())
        }
        let kind = { (cell: Int) in ends.firstIndex { cell < $0 } }
        let opacities = [0.85, 0.5, 0.28]
        return hoverTracked(GeometryReader { proxy in
            let gap: CGFloat = 2
            let cellWidth = (proxy.size.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            // 一列上下两格，按指针所在列上面那格的类别算
            let hovered = hoverX.flatMap { x in kind(min(columns - 1, max(0, Int(x / (cellWidth + gap)))) * 2) }
            HStack(spacing: gap) {
                ForEach(0..<columns, id: \.self) { column in
                    VStack(spacing: gap) {
                        ForEach(0..<2, id: \.self) { row in
                            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                .fill(kind(column * 2 + row).map {
                                    FanitoPalette.foreground.opacity(min(1, opacities[$0] + ($0 == hovered ? 0.15 : 0)))
                                } ?? FanitoPalette.track)
                        }
                    }
                }
            }
            .chartTooltip(hoverX == nil ? nil : ChartTooltip(
                title: FanitoLocalization.format("%@ of %@ used", PanelFormat.bytes(memory.usedBytes), PanelFormat.bytes(memory.totalBytes)),
                rows: [
                    .init(name: FanitoLocalization.string("App memory"), value: PanelFormat.bytes(apps), isEmphasized: hovered == 0),
                    .init(name: FanitoLocalization.string("Wired memory"), value: PanelFormat.bytes(wired), isEmphasized: hovered == 1),
                    .init(name: FanitoLocalization.string("Compressed"), value: PanelFormat.bytes(compressed), isEmphasized: hovered == 2),
                ]
            ), at: hoverX ?? 0, width: proxy.size.width)
        })
        .frame(height: 24)
        .fanitoAnimation(FanitoMotion.data, value: memory.usedBytes)
    }

    /// 磁盘最近 30 次采样的读写：一次一根柱，中线往上是读、往下是写，最新的在最右；悬停的那根加亮，其余压暗
    private var diskActivityBars: some View {
        let slots = 30
        let dates = Array(monitor.recentHistoryDates.suffix(slots))
        let reads = Array(monitor.diskReadHistory.suffix(slots))
        let writes = Array(monitor.diskWriteHistory.suffix(slots))
        let count = min(dates.count, reads.count, writes.count)
        // 采样不满 30 次时从右边排起
        let first = slots - count
        // 纵轴至少 1 MB/s，空闲时几 KB 的读写不会顶满
        let top = max((reads + writes).max() ?? 0, 1_000_000)
        return hoverTracked(GeometryReader { proxy in
            let slot = proxy.size.width / CGFloat(slots)
            let barWidth = max(1, slot - 1.6)
            let middle: CGFloat = 13
            let hovered = hoverX.flatMap { x -> Int? in
                let index = Int(x / slot) - first
                return (0..<count).contains(index) ? index : nil
            }
            ZStack(alignment: .topLeading) {
                ForEach(0..<count, id: \.self) { index in
                    let lit = index == hovered
                    let dim = hovered != nil && !lit ? 0.45 : 1
                    let up = max(1, CGFloat(reads[index] / top) * (middle - 1))
                    let down = max(1, CGFloat(writes[index] / top) * (proxy.size.height - middle - 1))
                    let x = CGFloat(first + index) * slot
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(FanitoPalette.foreground.opacity(lit ? 1 : 0.72 * dim))
                        .frame(width: barWidth, height: up)
                        .offset(x: x, y: middle - up)
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(FanitoPalette.foreground.opacity(lit ? 0.6 : 0.32 * dim))
                        .frame(width: barWidth, height: down)
                        .offset(x: x, y: middle + 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .historySlide(dates: dates, step: slot, isActive: monitor.isPanelVisible && hoverX == nil)
            .chartTooltip(hovered.map { index in
                ChartTooltip(title: ChartTooltip.time(dates[index]), rows: [
                    .init(name: FanitoLocalization.string("Read"), value: PanelFormat.rate(reads[index])),
                    .init(name: FanitoLocalization.string("Write"), value: PanelFormat.rate(writes[index])),
                ])
            }, at: hovered.map { CGFloat(first + $0) * slot + barWidth / 2 } ?? 0, width: proxy.size.width)
        })
        .frame(height: 24)
    }

    /// 网络指示灯：上排下载、下排上传，最近 30 次采样一次一个点，最新的在最右；
    /// 流量越大越亮（按对数，1 KB/s 到 50 MB/s），不到 1 KB/s 是暗点。悬停的那一列加亮，其余压暗
    private var networkLights: some View {
        let slots = 30
        let dates = Array(monitor.recentHistoryDates.suffix(slots))
        let downloads = Array(monitor.downloadHistory.suffix(slots))
        let uploads = Array(monitor.uploadHistory.suffix(slots))
        let count = min(dates.count, downloads.count, uploads.count)
        // 采样不满 30 次时从右边排起
        let first = slots - count
        let level = { (rate: Double) in min(1, log10(rate / 1_000) / log10(50_000)) }
        return hoverTracked(GeometryReader { proxy in
            let slot = proxy.size.width / CGFloat(slots)
            let hovered = hoverX.flatMap { x -> Int? in
                let index = Int(x / slot) - first
                return (0..<count).contains(index) ? index : nil
            }
            ZStack(alignment: .topLeading) {
                ForEach(0..<slots, id: \.self) { column in
                    let index = column - first
                    let lit = index == hovered
                    let dim = hovered != nil && !lit ? 0.45 : 1
                    ForEach(0..<2, id: \.self) { row in
                        let rate = index >= 0 ? (row == 0 ? downloads[index] : uploads[index]) : 0
                        let base = row == 0 ? 0.75 : 0.55
                        Circle()
                            .fill(rate < 1_000
                                ? (lit ? FanitoPalette.foreground.opacity(0.32) : FanitoPalette.track)
                                : FanitoPalette.foreground.opacity(lit ? 1 : (0.25 + base * level(rate)) * dim))
                            .frame(width: 4.5, height: 4.5)
                            .position(x: (CGFloat(column) + 0.5) * slot, y: row == 0 ? 6 : 18)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .historySlide(dates: dates, step: slot, isActive: monitor.isPanelVisible && hoverX == nil)
            .chartTooltip(hovered.map { index in
                ChartTooltip(title: ChartTooltip.time(dates[index]), rows: [
                    .init(name: FanitoLocalization.string("Download"), value: PanelFormat.rate(downloads[index])),
                    .init(name: FanitoLocalization.string("Upload"), value: PanelFormat.rate(uploads[index])),
                ])
            }, at: hovered.map { (CGFloat(first + $0) + 0.5) * slot } ?? 0, width: proxy.size.width)
        })
        .frame(height: 24)
    }

    /// 功率流向：左边插头进来多少瓦，中间整机用多少瓦，右边电池充放多少瓦；台式机只有插头到 Mac。
    /// 充电那段是绿色，插着电还在吃电池时电池瓦数标红；悬停的那段瓦数加亮
    private var powerFlow: some View {
        let power = snapshot.power
        let hasBattery = power.batteryPercent != nil
        let plugged = power.isExternalPowerConnected
        let battery = power.batteryWatts ?? 0
        let charging = battery > 0.5
        let draining = battery < -0.5
        let wire = FanitoPalette.foreground.opacity(0.45)
        let spark = FanitoPalette.foreground.opacity(0.95)
        let iconColor = { (active: Bool) in active ? FanitoPalette.foregroundSecondary : FanitoPalette.foregroundQuaternary }
        let textColor = { (active: Bool, lit: Bool) in
            lit ? FanitoPalette.foreground : iconColor(active)
        }
        return hoverTracked(GeometryReader { proxy in
            // 指针落在哪一段：插头、整机、电池（台式机只有前两段）
            let parts = hasBattery ? 3 : 2
            let hovered = hoverX.map { min(parts - 1, max(0, Int($0 / proxy.size.width * CGFloat(parts)))) }
            var nodes: [PowerFlowGraphic.Node] = [
                .init(symbol: "powerplug.fill", symbolSize: 10,
                      text: hasBattery ? (plugged ? Self.watts(power.adapterInputWatts) : "—") : nil,
                      iconColor: iconColor(plugged), textColor: textColor(plugged, hovered == 0)),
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
                        : textColor(charging || draining, hovered == 2)
                ))
                links.append(.init(direction: charging ? 1 : draining ? -1 : 0,
                                   color: charging ? FanitoPalette.green : wire,
                                   pulse: charging ? FanitoPalette.green : spark))
            }
            return PowerFlowGraphic(nodes: nodes, links: links, isVisible: monitor.isPanelVisible)
                .chartTooltip(hovered.map { powerTooltip(power, emphasized: $0) }, at: hoverX ?? 0, width: proxy.size.width)
        })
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
