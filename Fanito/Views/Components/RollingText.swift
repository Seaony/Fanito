import Accelerate
import AppKit
import QuartzCore

/// 数字滚动。观感照 SwiftUI 的 numericText 逐帧拟合，曲线和错开时间都是对着原动画量出来的，不要凭感觉改。
/// SwiftUI 只要有一个数字在滚，就按屏幕刷新率在本进程里重算、重画；这里每个字一个图层，动画交给系统合成层播放。
class RollingText: NSView {
    private struct Cell {
        let text: Substring
        let layer: CALayer
        let x: CGFloat
    }

    private(set) var text = NSAttributedString()
    private var cells: [Cell] = []
    private var line: (width: CGFloat, ascent: CGFloat, height: CGFloat) = (0, 0, 0)
    /// 左右各留的空白，和原来 SwiftUI 版的文字边距一致
    private let inset: CGFloat
    let trailing: Bool

    init(inset: CGFloat = 0, trailing: Bool = false) {
        self.inset = inset
        self.trailing = trailing
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: line.width + 2 * inset, height: line.height) }
    override var firstBaselineOffsetFromTop: CGFloat { line.ascent }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.sublayerTransform = CATransform3DMakeTranslation(originX, snap((bounds.height - line.height) / 2), 0)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render(animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        render(animated: false)
    }

    func setText(_ next: NSAttributedString) {
        guard !next.isEqual(to: text) else { return }
        // 只换颜色时直接重画，不滚动
        let changed = next.string != text.string && !text.string.isEmpty
        text = next
        render(animated: changed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    /// 字的横坐标以对齐的那一侧为零点。靠右时按像素取整，避免整行落在半个像素上发虚
    private var originX: CGFloat { trailing ? snap(bounds.width - inset) : inset }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }
    private func snap(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }

    private func render(animated: Bool) {
        guard let root = layer else { return }
        let scale = scale
        var next: [Cell] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let typeset = CTLineCreateWithAttributedString(text)
            let width = CTLineGetTypographicBounds(typeset, nil, nil, nil)
            // 行高和基线照 SwiftUI 的取整方式，换过来后上下位置不动
            var above: CGFloat = 0, below: CGFloat = 0
            text.enumerateAttribute(.font, in: NSRange(location: 0, length: text.length)) { value, _, _ in
                guard let font = value as? NSFont else { return }
                above = max(above, font.ascender.rounded())
                // 系统字体在 10、11 号时 SwiftUI 也留 3pt 下伸
                below = max(below, max(font.fontName.hasPrefix(".") ? 3 : 0, (-font.descender).rounded()))
            }
            line = (ceil(width * scale) / scale, above, above + below)
            next = Self.clusters(typeset, in: text.string).map { cluster in
                // 靠右对齐时以右边缘为基准，旧字留在原位滚出去
                let x = trailing ? cluster.x - line.width : cluster.x
                return Cell(text: cluster.text, layer: makeLayer(cluster, x: x), x: x)
            }
        }
        invalidateIntrinsicContentSize()
        needsLayout = true
        guard animated else {
            root.sublayers?.forEach { $0.removeFromSuperlayer() }
            next.forEach { root.addSublayer($0.layer) }
            cells = next
            return
        }
        cells = roll(from: cells, to: next, in: root)
    }

    /// 相同的开头和结尾只平移和换色，中间一段旧字滚出、新字滚入。两边各自从左到右错开，不成对出发
    private func roll(from old: [Cell], to new: [Cell], in root: CALayer) -> [Cell] {
        let shared = min(old.count, new.count)
        var result = new
        var head = 0
        while head < shared, old[head].text == new[head].text { head += 1 }
        var tail = 0
        while tail < shared - head, old[old.count - 1 - tail].text == new[new.count - 1 - tail].text { tail += 1 }
        for index in 0..<head { result[index] = slide(from: old[index], to: new[index], in: root) }
        for index in 1..<(tail + 1) { result[new.count - index] = slide(from: old[old.count - index], to: new[new.count - index], in: root) }
        let leaving = old[head..<(old.count - tail)]
        let entering = new[head..<(new.count - tail)]
        for (index, cell) in leaving.enumerated() {
            Roll.play(on: cell.layer, entering: false, delay: Roll.delay(index, of: leaving.count))
        }
        for (index, cell) in entering.enumerated() {
            root.addSublayer(cell.layer)
            Roll.play(on: cell.layer, entering: true, delay: Roll.delay(index, of: entering.count))
        }
        return result
    }

    private func slide(from old: Cell, to new: Cell, in root: CALayer) -> Cell {
        // 位置和颜色都没变就留着原来的图层，上一次还没滚完时接着滚
        if old.x == new.x, old.layer.contents as AnyObject? === new.layer.contents as AnyObject? { return old }
        old.layer.removeFromSuperlayer()
        root.addSublayer(new.layer)
        Roll.slide(new.layer, by: old.x - new.x, from: old.layer.contents)
        return new
    }

    // MARK: - 字形

    struct Cluster {
        let text: Substring
        let x: CGFloat
        let width: CGFloat
        let font: CTFont
        let color: CGColor
        let glyphs: [CGGlyph]
        let offsets: [CGPoint]
    }

    /// 按字拆开一行，保留排版算出的位置（含字距）
    private static func clusters(_ line: CTLine, in string: String) -> [Cluster] {
        var result: [Cluster] = []
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count)
            var positions = [CGPoint](repeating: .zero, count: count)
            var advances = [CGSize](repeating: .zero, count: count)
            var indices = [CFIndex](repeating: 0, count: count)
            let all = CFRange(location: 0, length: 0)
            CTRunGetGlyphs(run, all, &glyphs)
            CTRunGetPositions(run, all, &positions)
            CTRunGetAdvances(run, all, &advances)
            CTRunGetStringIndices(run, all, &indices)
            let attributes = CTRunGetAttributes(run) as! [NSAttributedString.Key: Any]
            let font = attributes[.font] as! CTFont
            let color = (attributes[.foregroundColor] as? NSColor ?? .labelColor).cgColor
            var start = 0
            while start < count {
                let index = String.Index(utf16Offset: indices[start], in: string)
                let range = string.rangeOfComposedCharacterSequence(at: index)
                var end = start + 1
                while end < count, range.contains(String.Index(utf16Offset: indices[end], in: string)) { end += 1 }
                let x = positions[start].x
                result.append(Cluster(
                    text: string[range], x: x, width: advances[start..<end].reduce(0) { $0 + $1.width }, font: font, color: color,
                    glyphs: Array(glyphs[start..<end]), offsets: positions[start..<end].map { CGPoint(x: $0.x - x, y: $0.y) }
                ))
                start = end
            }
        }
        return result
    }

    private func makeLayer(_ cluster: Cluster, x: CGFloat) -> CALayer {
        let size = CTFontGetSize(cluster.font)
        // 图层落在整像素上，零头画进图里，静止时和直接排版一样清晰
        let left = floor(x * scale) / scale
        let phase = ((x - left) * scale * 4).rounded(.down) / 4
        let image = GlyphImage.make(cluster, phase: phase, scale: scale)
        let glyph = CALayer()
        glyph.contentsScale = scale
        glyph.contents = image.levels[0]
        let baseline = line.height - line.ascent
        glyph.bounds = CGRect(origin: .zero, size: image.size)
        // 以字的正中缩放：水平取字宽中点，垂直取大写字母的半高
        let center = CGPoint(x: cluster.width / 2, y: CTFontGetCapHeight(cluster.font) / 2)
        glyph.anchorPoint = CGPoint(x: (image.pad + center.x) / image.size.width, y: (image.pad + image.descent + center.y) / image.size.height)
        glyph.position = CGPoint(x: left + center.x, y: baseline + center.y)
        glyph.setValue(size, forKey: "em")
        glyph.setValue(image, forKey: "image")
        return glyph
    }
}

/// 一个字的清晰图和逐级模糊的图。模糊在合成层里实时算很贵，预先画好再淡入淡出切换
final class GlyphImage: NSObject {
    static let blurs: [CGFloat] = [0, 0.02, 0.045, 0.08, 0.125, 0.19]
    let levels: [CGImage]
    let size: CGSize
    let pad: CGFloat
    let descent: CGFloat

    private static let cache: NSCache<NSString, GlyphImage> = {
        let cache = NSCache<NSString, GlyphImage>()
        cache.totalCostLimit = 8 << 20
        return cache
    }()

    static func make(_ cluster: RollingText.Cluster, phase: CGFloat, scale: CGFloat) -> GlyphImage {
        let components = (cluster.color.components ?? []).map { String(format: "%.3f", $0) }.joined(separator: ",")
        let key = "\(CTFontCopyPostScriptName(cluster.font))|\(CTFontGetSize(cluster.font))|\(CTFontCopyFontDescriptor(cluster.font).hashValue)|\(cluster.glyphs)|\(components)|\(phase)|\(scale)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = GlyphImage(cluster, phase: phase, scale: scale)
        cache.setObject(image, forKey: key, cost: image.levels.reduce(0) { $0 + $1.bytesPerRow * $1.height })
        return image
    }

    private init(_ cluster: RollingText.Cluster, phase: CGFloat, scale: CGFloat) {
        let font = cluster.font
        let em = CTFontGetSize(font)
        pad = ceil(em * Self.blurs.last! * 2.6)
        descent = ceil(CTFontGetDescent(font))
        size = CGSize(width: ceil(cluster.width) + 1 + 2 * pad, height: ceil(CTFontGetAscent(font)) + descent + 2 * pad)
        let width = Int(size.width * scale), height = Int(size.height * scale)
        let row = width * 4
        func context(_ data: UnsafeMutableRawPointer?) -> CGContext {
            CGContext(data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        }
        let base = context(nil)
        base.setShouldSubpixelPositionFonts(true)
        base.setShouldSubpixelQuantizeFonts(false)
        base.scaleBy(x: scale, y: scale)
        base.setFillColor(cluster.color)
        let origin = CGPoint(x: pad + phase / scale, y: pad + descent)
        CTFontDrawGlyphs(font, cluster.glyphs, cluster.offsets.map { CGPoint(x: origin.x + $0.x, y: origin.y + $0.y) },
                         cluster.glyphs.count, base)
        levels = Self.blurs.map { blur in
            guard blur > 0 else { return base.makeImage()! }
            let sigma = Float(blur * em * scale)
            let radius = max(1, Int((sigma * 2.6).rounded(.up)))
            var kernel = (-radius...radius).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
            let sum = kernel.reduce(0, +)
            kernel = kernel.map { $0 / sum }
            let output = context(nil)
            var source = vImage_Buffer(data: base.data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: row)
            var target = vImage_Buffer(data: output.data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: row)
            Self.blur(&source, &target, kernel)
            return output.makeImage()!
        }
    }

    private static func blur(_ source: inout vImage_Buffer, _ target: inout vImage_Buffer, _ kernel: [Float]) {
        let count = UInt32(kernel.count)
        // vImage 的 8 位卷积用整数核。1 倍屏的小字几乎不模糊，中心系数接近 1，乘数不能超过 Int16 的上限
        let fixed = kernel.map { Int16($0 * Float(Int16.max)) }
        let divisor = fixed.reduce(Int32(0)) { $0 + Int32($1) }
        var middle = vImage_Buffer()
        vImageBuffer_Init(&middle, source.height, source.width, 32, vImage_Flags(kvImageNoFlags))
        defer { free(middle.data) }
        let flags = vImage_Flags(kvImageEdgeExtend)
        vImageConvolve_ARGB8888(&source, &middle, nil, 0, 0, fixed, 1, count, divisor, nil, flags)
        vImageConvolve_ARGB8888(&middle, &target, nil, 0, 0, fixed, count, 1, divisor, nil, flags)
    }
}

/// 量出来的曲线。位移、模糊都按字号等比
nonisolated enum Roll {
    static let spread = 0.16
    static let maximumStep = 0.117
    static let distance = 0.45
    static let smallest = 0.4
    static let duration = 0.7
    private static let frames = 42

    /// 透明度、缩放、模糊：周期 1/3 秒的临界阻尼弹簧，返回还剩多少没走完
    static func fade(_ t: Double) -> Double {
        let w = 6 * Double.pi
        return (1 + w * t) * exp(-w * t)
    }

    /// 位移：周期 0.4 秒、阻尼 0.55，会冲过头一点再回来
    static func travel(_ t: Double) -> Double {
        let w = 5 * Double.pi, z = 0.55
        let d = w * (1 - z * z).squareRoot()
        return exp(-z * w * t) * (cos(d * t) + z * w / d * sin(d * t))
    }

    /// 一串字固定在 0.16 秒内依次出发，字少时每个最多隔 0.117 秒
    static func delay(_ index: Int, of count: Int) -> Double {
        count > 1 ? Double(index) * min(spread / Double(count - 1), maximumStep) : 0
    }

    private static let times = (0...frames).map { Double($0) / Double(frames) }
    private static let keyTimes = times.map { NSNumber(value: $0) }
    private static let fades = times.map { fade($0 * duration) }
    private static let travels = times.map { travel($0 * duration) }

    @MainActor static func play(on layer: CALayer, entering: Bool, delay: Double) {
        guard let em = layer.value(forKey: "em") as? CGFloat, let image = layer.value(forKey: "image") as? GlyphImage else { return }
        func keyframes(_ path: String, _ value: (Int) -> Double) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: path)
            animation.values = (0...frames).map(value)
            animation.keyTimes = keyTimes
            return animation
        }
        // 滚入：从下方 0.45 个字号处进来；滚出：往上走同样的距离
        let rest = { entering ? fades[$0] : 1 - fades[$0] }
        let blur = CAKeyframeAnimation(keyPath: "contents")
        let sigmas = (0...frames).map { GlyphImage.blurs.last! * rest($0) }
        blur.values = sigmas.map { sigma in image.levels[GlyphImage.blurs.indices.min { abs(GlyphImage.blurs[$0] - sigma) < abs(GlyphImage.blurs[$1] - sigma) }!] }
        blur.keyTimes = keyTimes
        let group = CAAnimationGroup()
        group.animations = [
            keyframes("opacity") { 1 - rest($0) },
            keyframes("transform.scale") { 1 - (1 - smallest) * rest($0) },
            keyframes("transform.translation.y") { distance * em * (entering ? -travels[$0] : 1 - travels[$0]) },
            blur
        ]
        group.duration = duration
        group.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        group.fillMode = entering ? .backwards : .both
        group.isRemovedOnCompletion = entering
        if !entering {
            CATransaction.begin()
            CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        }
        layer.add(group, forKey: "roll")
        if !entering { CATransaction.commit() }
    }

    @MainActor static func slide(_ layer: CALayer, by offset: CGFloat, from contents: Any?) {
        let shift = CABasicAnimation(keyPath: "transform.translation.x")
        shift.fromValue = offset
        shift.toValue = 0
        let recolor = CABasicAnimation(keyPath: "contents")
        recolor.fromValue = contents
        let animation = CAAnimationGroup()
        animation.animations = [abs(offset) > 0.01 ? shift : nil, contents as AnyObject? !== layer.contents as AnyObject? ? recolor : nil].compactMap { $0 }
        guard animation.animations?.isEmpty == false else { return }
        animation.duration = 0.24
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil)
        animation.fillMode = .backwards
        layer.add(animation, forKey: "slide")
    }
}
