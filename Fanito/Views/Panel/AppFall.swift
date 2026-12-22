import AppKit

/// 从占用排行退出的应用：图标离开那一行，直接被吸进电源区块的黑洞，越近拉得越细长。
/// 图标横切成细条，每条的轨迹一次算好交给系统合成器播放，主线程不逐帧参与。
final class AppFallView: NSView {
    static let duration: CFTimeInterval = 0.95
    private static let slices = 30
    private static let frames = 57
    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }

    // 盖在整个面板内容上，点击和悬停都穿过去
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// `rect` 是图标现在的位置，`hole` 是黑洞中心，都用本视图坐标；图标整个进去后调用 `swallowed`。
    func drop(_ icon: CGImage, from rect: CGRect, into hole: CGPoint, swallowed: @escaping () -> Void) {
        guard let layer else { return }
        let start = CGPoint(x: rect.midX, y: rect.midY)
        let times = (0...Self.frames).map { Double($0) / Double(Self.frames) }
        let height = rect.height / CGFloat(Self.slices)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var strips: [CALayer] = []
        CATransaction.setCompletionBlock { [weak self] in
            strips.forEach { $0.removeFromSuperlayer() }
            // 吸进去之前面板就关了的话，视图已经不在窗口里
            if self?.window != nil { swallowed() }
        }
        // 后面的细条先加，头部盖在上面
        for index in (0..<Self.slices).reversed() {
            let steps = times.map { Self.step(index, time: $0, from: start, to: hole, size: rect.width) }
            let strip = CALayer()
            strip.contents = icon
            strip.contentsRect = CGRect(x: 0, y: CGFloat(index) / CGFloat(Self.slices), width: 1, height: 1 / CGFloat(Self.slices))
            strip.bounds = CGRect(x: 0, y: 0, width: rect.width, height: height)
            strip.anchorPoint = CGPoint(x: 0.5, y: 0)
            strip.position = .zero
            strip.opacity = 0
            let move = CAKeyframeAnimation(keyPath: "transform")
            move.values = steps.map { step in
                var transform = CATransform3DMakeTranslation(step.point.x, step.point.y, 0)
                transform = CATransform3DRotate(transform, step.angle, 0, 0, 1)
                transform = CATransform3DTranslate(transform, 0, step.offset, 0)
                return NSValue(caTransform3D: CATransform3DScale(transform, step.width / rect.width, step.length / height, 1))
            }
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = steps.map(\.opacity)
            let group = CAAnimationGroup()
            group.animations = [move, fade]
            group.duration = Self.duration
            strip.add(group, forKey: "fall")
            layer.addSublayer(strip)
            strips.append(strip)
        }
        CATransaction.commit()
    }

    private struct Step {
        var point: CGPoint
        var angle: CGFloat
        /// 还没拉开时，细条沿图标高度方向各就各位
        var offset: CGFloat
        var width: CGFloat
        var length: CGFloat
        var opacity: CGFloat
    }

    /// 第 `index` 条在 `time`（0…1）时的位置和形状：头部越落越快，尾巴落后得越来越多，图标就被拉成一根
    private static func step(_ index: Int, time: Double, from start: CGPoint, to hole: CGPoint, size: CGFloat) -> Step {
        let head = min(1, pow(time, 1.7))
        let lag = 0.015 + 0.3 * pow(time, 3)
        let n = Double(slices)
        let ahead = max(0, head - lag * Double(index) / n)
        let point = path(ahead, from: start, to: hole)
        let behind = path(max(0, head - lag * Double(index + 1) / n), from: start, to: hole)
        // 方向取轨迹的切线，不取两条之间的连线：起步时有的条还没动，连线没有方向，图标会裂开
        let bend = bend(from: start, to: hole)
        let dx = (1 - ahead) * (bend.x - start.x) + ahead * (hole.x - bend.x)
        let dy = (1 - ahead) * (bend.y - start.y) + ahead * (hole.y - bend.y)
        let distance = hypot(hole.x - point.x, hole.y - point.y)
        let rest = size / CGFloat(slices)
        let stretch = hypot(point.x - behind.x, point.y - behind.y)
        // 前几帧从端正的图标慢慢转到朝着黑洞
        let turn = min(1, time * 5)
        return Step(
            point: point,
            angle: (atan2(dy, dx) + .pi / 2) * turn,
            offset: max(0, 1 - stretch / rest) * (CGFloat(index) - CGFloat(slices) / 2) * rest,
            width: size * (0.16 + 0.84 * min(1, distance / 90)),
            length: max(rest, stretch) + 0.7,
            // 碰到视界就消失
            opacity: ahead >= 1 ? 0 : min(1, distance / 9)
        )
    }

    private static func bend(from start: CGPoint, to hole: CGPoint) -> CGPoint {
        CGPoint(x: (start.x + hole.x) / 2 - 40, y: (start.y + hole.y) / 2 - 20)
    }

    /// 几乎直着落下去，只带一点弧
    private static func path(_ s: Double, from start: CGPoint, to hole: CGPoint) -> CGPoint {
        let u = 1 - s
        let bend = bend(from: start, to: hole)
        return CGPoint(x: u * u * start.x + 2 * u * s * bend.x + s * s * hole.x,
                       y: u * u * start.y + 2 * u * s * bend.y + s * s * hole.y)
    }
}
