import AppKit
import SwiftUI

/// 电源块的功率流向：上排图标、下排瓦数，图标之间用 S 形弯线连起来，电脑两边的两根左右镜像。
/// 线末端的箭头指电流去向，没电流的段画虚线；每 2.8 秒一个光点顺着线跑一趟，跑进电脑时电脑图标亮一下
struct PowerFlowGraphic: View {
    struct Node {
        var symbol: String
        var symbolSize: CGFloat
        /// 图标下的瓦数，nil 不写
        var text: String?
        var iconColor: Color
        var textColor: Color
        /// 中间的电脑：瓦数大一号、加粗
        var isMain = false
    }

    struct Link {
        /// 1 往右、-1 往左、0 没有电流
        var direction: Int
        var color: Color
        /// 光点的颜色
        var pulse: Color
    }

    let nodes: [Node]
    let links: [Link]
    /// 面板关着时光点停下，不在后台空转
    var isVisible = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private static let period = 2.8
    private static let iconY: CGFloat = 7
    private static let labelY: CGFloat = 19.5
    private static let solidStroke = StrokeStyle(lineWidth: 1.5, lineCap: .round)
    private static let dashedStroke = StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 3])
    private static let chevronStroke = StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
    private static let chevronPath: Path = {
        var path = Path()
        path.move(to: CGPoint(x: -3, y: -3))
        path.addLine(to: CGPoint(x: 0.5, y: 0))
        path.addLine(to: CGPoint(x: -3, y: 3))
        return path
    }()
    private static let haloCirclePath = Path(ellipseIn: CGRect(x: -6.5, y: -6.5, width: 13, height: 13))
    private static let corePath = Path(ellipseIn: CGRect(x: -3, y: -1.1, width: 6, height: 2.2))

    @MainActor
    private static var cachedHalfWidths: [String: CGFloat] = [:]

    var body: some View {
        GeometryReader { proxy in
            let xs = Self.positions(count: nodes.count, width: proxy.size.width)
            let wires = links.indices.map { wire(index: $0, xs: xs) }
            let animating = isVisible && !reduceMotion && links.contains { $0.direction != 0 }
            ZStack(alignment: .topLeading) {
                // 静态连线、箭头和非主节点图标只随数据变化重画，不进 120Hz 动画循环
                Canvas { canvas, _ in drawStaticWires(&canvas, wires: wires) }
                ForEach(nodes.indices, id: \.self) { index in
                    if !nodes[index].isMain {
                        icon(nodes[index], glow: 0)
                            .position(x: xs[index], y: Self.iconY)
                    }
                }
                // 只有光点和主节点到达高亮需要随时间驱动
                TimelineView(.animation(paused: !animating)) { context in
                    let time = animating ? context.date.timeIntervalSinceReferenceDate : nil
                    ZStack(alignment: .topLeading) {
                        if let time {
                            Canvas { canvas, _ in drawPulses(&canvas, wires: wires, time: time) }
                        }
                        ForEach(nodes.indices, id: \.self) { index in
                            if nodes[index].isMain {
                                icon(nodes[index], glow: arrivalGlow(time: time))
                                    .position(x: xs[index], y: Self.iconY)
                            }
                        }
                    }
                }
                ForEach(nodes.indices, id: \.self) { index in
                    if let text = nodes[index].text {
                        label(text, node: nodes[index])
                            .position(x: xs[index], y: Self.labelY)
                    }
                }
            }
        }
        .frame(height: 24)
        .monospacedDigit()
    }

    private func icon(_ node: Node, glow: Double) -> some View {
        Image(systemName: node.symbol)
            .font(.system(size: node.symbolSize, weight: .medium))
            .foregroundStyle(node.iconColor)
            .shadow(color: glow > 0.01 ? FanitoPalette.foreground.opacity(0.9 * glow) : .clear, radius: 3)
            .fixedSize()
    }

    /// 瓦数变化时数字滚动
    private func label(_ text: String, node: Node) -> some View {
        Text(text)
            .font(.system(size: node.isMain ? 11 : 10, weight: node.isMain ? .bold : .semibold))
            .foregroundStyle(node.textColor)
            .lineLimit(1)
            .fixedSize()
            .fanitoNumericTransition(text)
    }

    // MARK: 线

    private struct Wire {
        let start, control1, control2, end: CGPoint
        let path: Path
        let endAngle: CGFloat

        init(start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint) {
            self.start = start
            self.control1 = control1
            self.control2 = control2
            self.end = end
            var p = Path()
            p.move(to: start)
            p.addCurve(to: end, control1: control1, control2: control2)
            self.path = p
            self.endAngle = atan2(3 * (end.y - control2.y), 3 * (end.x - control2.x))
        }

        func point(at t: CGFloat) -> CGPoint {
            let u = 1 - t
            let a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * start.x + b * control1.x + c * control2.x + d * end.x,
                           y: a * start.y + b * control1.y + c * control2.y + d * end.y)
        }

        /// 线在 t 处的走向角度
        func angle(at t: CGFloat) -> CGFloat {
            let u = 1 - t
            let dx = 3 * u * u * (control1.x - start.x) + 6 * u * t * (control2.x - control1.x) + 3 * t * t * (end.x - control2.x)
            let dy = 3 * u * u * (control1.y - start.y) + 6 * u * t * (control2.y - control1.y) + 3 * t * t * (end.y - control2.y)
            return atan2(dy, dx)
        }
    }

    /// 两个节点时放两端，三个时放左中右
    private static func positions(count: Int, width: CGFloat) -> [CGFloat] {
        (count == 2 ? [0.1, 0.9] : [0.1, 0.5, 0.9]).map { $0 * width }
    }

    /// 线从图标边上空出 3.5pt 开始；先往上拱再往下弯，电脑右边那根和左边那根左右镜像。
    /// 线一律按左到右算，电往左流时把路径倒过来，光点和箭头就跟着电流走
    private func wire(index: Int, xs: [CGFloat]) -> Wire {
        let a = xs[index] + Self.halfWidth(nodes[index]) + 3.5
        let b = xs[index + 1] - Self.halfWidth(nodes[index + 1]) - 3.5
        let w = b - a, y = Self.iconY
        var c1 = CGPoint(x: a + w * 0.35, y: y - 11)
        var c2 = CGPoint(x: b - w * 0.35, y: y + 11)
        if index == 1 {
            (c1, c2) = (CGPoint(x: a + b - c2.x, y: c2.y), CGPoint(x: a + b - c1.x, y: c1.y))
        }
        let left = CGPoint(x: a, y: y), right = CGPoint(x: b, y: y)
        return links[index].direction < 0
            ? Wire(start: right, control1: c2, control2: c1, end: left)
            : Wire(start: left, control1: c1, control2: c2, end: right)
    }

    @MainActor
    private static func halfWidth(_ node: Node) -> CGFloat {
        let cacheKey = "\(node.symbol)_\(node.symbolSize)"
        if let cached = cachedHalfWidths[cacheKey] { return cached }
        let configuration = NSImage.SymbolConfiguration(pointSize: node.symbolSize, weight: .medium)
        let image = NSImage(systemSymbolName: node.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        let result = (image?.size.width ?? node.symbolSize) / 2
        cachedHalfWidths[cacheKey] = result
        return result
    }

    private func drawStaticWires(_ canvas: inout GraphicsContext, wires: [Wire]) {
        for (index, wire) in wires.enumerated() {
            let link = links[index]
            guard link.direction != 0 else {
                canvas.stroke(wire.path, with: .color(FanitoPalette.foreground.opacity(0.16)), style: Self.dashedStroke)
                continue
            }
            canvas.stroke(wire.path, with: .color(link.color), style: Self.solidStroke)

            // 箭头顺着线末端的走向
            var head = canvas
            head.translateBy(x: wire.end.x, y: wire.end.y)
            head.rotate(by: .radians(wire.endAngle))
            head.stroke(Self.chevronPath, with: .color(link.color), style: Self.chevronStroke)
        }
    }

    private func drawPulses(_ canvas: inout GraphicsContext, wires: [Wire], time: Double) {
        let haloStrength = colorScheme == .dark ? 0.85 : 0.22
        for (index, wire) in wires.enumerated() {
            let link = links[index]
            guard link.direction != 0 else { continue }
            let phase = Self.phase(time: time, index: index)
            let fade = phase < 0.08 ? phase / 0.08 : phase < 0.5 ? 1 : phase < 0.58 ? 1 - (phase - 0.5) / 0.08 : 0
            guard fade > 0 else { continue }
            let t = CGFloat(UnitCurve.easeIn.value(at: min(1, phase / 0.5)))
            let point = wire.point(at: t)
            var spot = canvas
            spot.translateBy(x: point.x, y: point.y)
            spot.rotate(by: .radians(wire.angle(at: t)))
            spot.opacity = fade
            // 先按椭圆纵横比缩放再绘圆形径向渐变，上下沿同样平滑淡出到 0，避免离屏高斯模糊
            var halo = spot
            halo.scaleBy(x: 1, y: 0.5)
            let haloGradient = Gradient(stops: [
                .init(color: link.pulse.opacity(haloStrength), location: 0),
                .init(color: link.pulse.opacity(haloStrength * 0.45), location: 0.48),
                .init(color: link.pulse.opacity(0), location: 1),
            ])
            halo.fill(
                Self.haloCirclePath,
                with: .radialGradient(haloGradient, center: .zero, startRadius: 0, endRadius: 6.5)
            )
            spot.fill(Self.corePath, with: .color(link.pulse))
        }
    }

    /// 这根线在当前周期里走到哪（0～1）
    private static func phase(time: Double, index: Int) -> Double {
        let local = (time - Double(index) * 0.35).truncatingRemainder(dividingBy: period)
        return (local < 0 ? local + period : local) / period
    }

    /// 往电脑跑的光点到达时，电脑图标亮一下：先快速亮起，再慢慢暗下去
    private func arrivalGlow(time: Double?) -> Double {
        guard let time else { return 0 }
        var best = 0.0
        for index in links.indices {
            let intoMain = index == 0 ? links[index].direction > 0 : links[index].direction < 0
            guard intoMain else { continue }
            let phase = Self.phase(time: time, index: index)
            if phase < 0.48 || phase > 0.72 { continue }
            let value = phase < 0.56 ? (phase - 0.48) / 0.08 : 1 - (phase - 0.56) / 0.16
            if value > best { best = value }
        }
        return best
    }
}
