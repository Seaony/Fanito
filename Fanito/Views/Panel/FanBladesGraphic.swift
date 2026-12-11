import SwiftUI

/// 单色四叶风扇：四片叶子深浅不同，转速越高转得越快（约 2000 / 转速 秒一圈）
struct FanBladesGraphic: View {
    var rpm: Double
    var size: CGFloat = 34
    /// 面板关着时停转，不在后台空转
    var isActive = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var clock = FanBladesClock()

    var body: some View {
        let spinning = rpm > 0 && !reduceMotion && isActive
        TimelineView(.animation(paused: !spinning)) { context in
            Canvas { canvas, canvasSize in
                Self.draw(&canvas, size: canvasSize, angle: spinning ? clock.angle(at: context.date, rpm: rpm) : 0)
            }
        }
        .frame(width: size, height: size)
        .onChange(of: spinning) { clock.reset() }
        .accessibilityHidden(true)
    }

    private static let petal: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 50, y: 47))
        path.addCurve(to: CGPoint(x: 27, y: 22), control1: CGPoint(x: 44, y: 36), control2: CGPoint(x: 30, y: 32))
        path.addCurve(to: CGPoint(x: 45, y: 8), control1: CGPoint(x: 24, y: 12), control2: CGPoint(x: 35, y: 6))
        path.addCurve(to: CGPoint(x: 57, y: 36), control1: CGPoint(x: 56, y: 10), control2: CGPoint(x: 61, y: 22))
        path.addCurve(to: CGPoint(x: 50, y: 47), control1: CGPoint(x: 56, y: 41), control2: CGPoint(x: 53, y: 45))
        path.closeSubpath()
        return path
    }()

    /// 叶片的初始角度与不透明度
    private static let blades: [(degrees: Double, opacity: Double)] = [(-20, 0.92), (70, 0.62), (160, 0.42), (250, 0.26)]

    private static let ringPath = Path(ellipseIn: CGRect(x: 3, y: 3, width: 94, height: 94))
    private static let hubPath = Path(ellipseIn: CGRect(x: 42, y: 42, width: 16, height: 16))
    /// 预先把 4 片叶子转到各自角度，每帧只需旋转画布一次，避免 4 次上下文复制和 12 次矩阵变换
    private static let preRotatedBlades: [(path: Path, opacity: Double)] = blades.map { blade in
        let radians = CGFloat(blade.degrees * .pi / 180)
        let transform = CGAffineTransform(translationX: 50, y: 50)
            .rotated(by: radians)
            .translatedBy(x: -50, y: -50)
        return (petal.applying(transform), blade.opacity)
    }

    private static func draw(_ canvas: inout GraphicsContext, size: CGSize, angle: Double) {
        let scale = min(size.width, size.height) / 100
        let ink = FanitoPalette.foreground
        canvas.translateBy(x: (size.width - 100 * scale) / 2, y: (size.height - 100 * scale) / 2)
        canvas.scaleBy(x: scale, y: scale)

        canvas.fill(ringPath, with: .color(ink.opacity(0.06)))
        canvas.stroke(ringPath, with: .color(ink.opacity(0.16)), lineWidth: 2)

        var rotated = canvas
        rotated.translateBy(x: 50, y: 50)
        rotated.rotate(by: .degrees(angle))
        rotated.translateBy(x: -50, y: -50)
        for blade in preRotatedBlades {
            rotated.fill(blade.path, with: .color(ink.opacity(blade.opacity)))
        }

        canvas.fill(hubPath, with: .color(ink.opacity(0.95)))
    }
}

extension FanBladesGraphic {
    /// 菜单栏用的同一个风扇：叶片形状照面板，但四片都画实心，轴心外挖一圈细缝分开；
    /// 菜单栏只有 16pt，深浅叶片在那里发虚。用黑色画，交给系统按菜单栏前景色着色
    static func drawTemplate(in context: CGContext, rect: CGRect) {
        let scale = min(rect.width, rect.height) / 100
        context.saveGState()
        // 面板坐标 y 向下，这里翻过来
        context.translateBy(x: rect.midX - 50 * scale, y: rect.midY + 50 * scale)
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(gray: 0, alpha: 1)
        for blade in preRotatedBlades {
            context.addPath(blade.path.cgPath)
            context.fillPath()
        }
        context.setBlendMode(.clear)
        context.fillEllipse(in: CGRect(x: 41, y: 41, width: 18, height: 18))
        context.setBlendMode(.normal)
        context.fillEllipse(in: CGRect(x: 44.5, y: 44.5, width: 11, height: 11))
        context.restoreGState()
    }
}

/// 累计旋转角度：转速变化时角度连续，不会跳
private final class FanBladesClock {
    private var current = 0.0
    private var last: Date?

    func angle(at date: Date, rpm: Double) -> Double {
        if let last {
            let delta = date.timeIntervalSince(last)
            // 隔得太久（刚恢复）当作没走
            if delta > 0, delta < 0.25 { current += delta * rpm / 2000 * 360 }
        }
        last = date
        return current.truncatingRemainder(dividingBy: 360)
    }

    func reset() { last = nil }
}
