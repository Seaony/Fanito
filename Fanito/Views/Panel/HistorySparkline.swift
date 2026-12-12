import SwiftUI

struct HistorySeries {
    let name: String
    let values: [Double]
    var opacity = 0.7
    var showsFill = false
    let format: (Double) -> String
}

/// 灰阶历史折线：一条淡填充加一条线，悬停显示时间和各序列的数值
struct HistorySparkline: View {
    let series: [HistorySeries]
    let dates: [Date]
    /// 面板开着时跟着采样匀速左移
    var slides = false
    @State private var hoveredIndex: Int?

    private var sampleCount: Int { series.map(\.values.count).max() ?? 0 }

    var body: some View {
        GeometryReader { proxy in
            let bounds = sharedBounds
            ZStack(alignment: .topLeading) {
                ForEach(Array(series.enumerated()), id: \.offset) { _, item in
                    seriesPath(item, in: proxy.size, bounds: bounds)
                }
                if let index = hoveredIndex, sampleCount > 1 {
                    let x = CGFloat(index) / CGFloat(sampleCount - 1) * proxy.size.width
                    Rectangle()
                        .fill(FanitoPalette.foregroundTertiary.opacity(0.7))
                        .frame(width: 1, height: proxy.size.height)
                        .position(x: x, y: proxy.size.height / 2)
                    ForEach(Array(series.enumerated()), id: \.offset) { _, item in
                        if item.values.indices.contains(index) {
                            Circle()
                                .fill(FanitoPalette.foreground.opacity(item.opacity + 0.2))
                                .frame(width: 6, height: 6)
                                .position(point(index, item.values[index], in: proxy.size, bounds: bounds))
                        }
                    }
                }
            }
            .historySlide(dates: dates, step: sampleCount > 1 ? proxy.size.width / CGFloat(sampleCount - 1) : 0,
                          isActive: slides && hoveredIndex == nil)
            .chartTooltip(hoveredIndex.map(tooltip), at: hoveredX(in: proxy.size.width), width: proxy.size.width)
            .allowsHitTesting(false)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay {
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard sampleCount > 0 else { return }
                            let fraction = min(max(location.x / max(1, proxy.size.width), 0), 1)
                            let index = Int((fraction * CGFloat(sampleCount - 1)).rounded())
                            if index != hoveredIndex { hoveredIndex = index }
                        case .ended:
                            hoveredIndex = nil
                        }
                    }
            }
        }
        .onDisappear { hoveredIndex = nil }
        .accessibilityLabel(FanitoLocalization.string("Interactive history chart"))
    }

    // MARK: 绘制

    @ViewBuilder
    private func seriesPath(_ item: HistorySeries, in size: CGSize, bounds: (CGFloat, CGFloat)) -> some View {
        let points = item.values.enumerated().map {
            point($0.offset, $0.element, in: size, bounds: bounds, count: item.values.count)
        }
        if points.count > 1 {
            if item.showsFill {
                Path { path in
                    path.move(to: CGPoint(x: points[0].x, y: size.height))
                    points.forEach { path.addLine(to: $0) }
                    path.addLine(to: CGPoint(x: points[points.count - 1].x, y: size.height))
                    path.closeSubpath()
                }
                .fill(FanitoPalette.foreground.opacity(0.07))
            }
            Path { path in
                path.move(to: points[0])
                points.dropFirst().forEach { path.addLine(to: $0) }
            }
            .stroke(
                FanitoPalette.foreground.opacity(item.opacity),
                style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
            )
        }
    }

    private func point(
        _ index: Int,
        _ value: Double,
        in size: CGSize,
        bounds: (CGFloat, CGFloat),
        count: Int? = nil
    ) -> CGPoint {
        let total = count ?? sampleCount
        let range = max(0.001, bounds.1 - bounds.0)
        return CGPoint(
            x: CGFloat(index) / CGFloat(max(1, total - 1)) * size.width,
            y: 1 + (size.height - 2) * (1 - (CGFloat(value) - bounds.0) / range)
        )
    }

    /// 所有序列共用纵轴，上下留 15% 余量
    private var sharedBounds: (CGFloat, CGFloat) {
        let all = series.flatMap(\.values)
        guard let low = all.min(), let high = all.max() else { return (0, 1) }
        let pad = (high - low) * 0.15
        return (CGFloat(low - pad), CGFloat(high + pad))
    }

    // MARK: 悬停提示

    private func hoveredX(in width: CGFloat) -> CGFloat {
        guard let hoveredIndex, sampleCount > 1 else { return 0 }
        return CGFloat(hoveredIndex) / CGFloat(sampleCount - 1) * width
    }

    private func tooltip(index: Int) -> ChartTooltip {
        ChartTooltip(
            title: dates.indices.contains(index) ? ChartTooltip.time(dates[index]) : nil,
            rows: series.filter { $0.values.indices.contains(index) }.map {
                ChartTooltip.Row(name: $0.name, value: $0.format($0.values[index]))
            }
        )
    }
}

private struct HistorySlide: ViewModifier {
    let dates: [Date]
    let step: CGFloat
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var completedSample: Date?

    @ViewBuilder
    func body(content: Content) -> some View {
        if isActive, !reduceMotion, step > 0, dates.count >= 2, let latest = dates.last {
            // 滑完一格的时长取最近两次采样的间隔，和实际采样节奏一致
            let interval = min(max(latest.timeIntervalSince(dates[dates.count - 2]), 0.2), 3)
            // 滑完后停帧，下一次采样的时间戳变化时自动继续。
            TimelineView(.animation(paused: completedSample == latest)) { context in
                let progress = min(1, max(0, context.date.timeIntervalSince(latest) / interval))
                content.offset(x: step * (1 - progress))
                    .onChange(of: progress == 1 ? latest : nil, initial: true) { _, finished in
                        if let finished { completedSample = finished }
                    }
            }
            // 左右裁在图内，上下多留一点给悬停的圆点
            .mask { Rectangle().padding(.vertical, -8) }
        } else {
            content
        }
    }
}

/// 面板里各种小图共用的悬停浮层：可选的标题行（时间、名称）加几行「名字　数值」
struct ChartTooltip: View {
    struct Row {
        let name: String
        let value: String
        /// 指针正落在这一项上时名字加亮
        var isEmphasized = false
    }

    var title: String?
    let rows: [Row]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
                    .foregroundStyle(FanitoPalette.foregroundSecondary)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    Text(row.name)
                        .foregroundStyle(row.isEmphasized ? FanitoPalette.foreground : FanitoPalette.foregroundSecondary)
                    Spacer(minLength: 0)
                    Text(row.value)
                        .fontWeight(.semibold)
                }
            }
        }
        .font(.system(size: 10.5))
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minWidth: 104)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PanelCellFill()))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(FanitoPalette.panelLine, lineWidth: 0.5))
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
        .fixedSize()
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().second().locale(FanitoLocalization.currentLanguage.locale))
    }
}

extension View {
    /// 历史小图跟着采样匀速左移：新采样到来时整张图还停在上一刻的位置，随后在一个采样间隔里滑过一格，
    /// 不再每次整格跳。dates 是这张图用到的采样时间，step 是一格的宽度；面板关着或开了「减弱动态效果」时不动。
    /// 指针悬停时调用方传 isActive = false：图停在最新位置，悬停按格子算出的那一项就是指针下画着的那一项
    func historySlide(dates: [Date], step: CGFloat, isActive: Bool) -> some View {
        modifier(HistorySlide(dates: dates, step: step, isActive: isActive))
    }

    /// 浮层贴在图的上方 4pt，水平跟着指针，左右收在图的宽度以内
    func chartTooltip(_ tooltip: ChartTooltip?, at x: CGFloat, width: CGFloat) -> some View {
        overlay(alignment: .topLeading) {
            // 对齐偏移要加在固定存在的 ZStack 上，直接加在 if 里的视图上不生效
            ZStack { if let tooltip { tooltip } }
                .alignmentGuide(.leading) { size in -min(max(x - size.width / 2, 0), max(0, width - size.width)) }
                .alignmentGuide(.top) { size in size.height + 4 }
                .allowsHitTesting(false)
        }
    }
}
