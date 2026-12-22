import AppKit

/// 一次采样重画一次历史图，采样之间只在合成层平移一格。悬停时取消位移，保证指针和读数一致。
final class HistorySparkline: NSView {
    override var isFlipped: Bool { true }
    private let id: SystemBlockID
    private var dates: [Date] = []
    /// nil 是那一秒没读到，图上留空，不能画成 0
    private var primary: [Double?] = []
    private var secondary: [Double?] = []
    private var hovered: Int?
    private var active = false
    private let slots = 30
    /// GPU 折线固定画最近 60 秒该有的点数并靠右对齐。按窗口里实际点数铺满时点数会多一个少一个地跳，格宽跟着变，滑动就会往回缩一下
    private var gpuSlots = 60
    var step: CGFloat {
        bounds.width / CGFloat(id == .gpu ? gpuSlots - 1 : slots)
    }
    private var first: Int { (id == .gpu ? gpuSlots : slots) - dates.count }

    init(id: SystemBlockID, frame: NSRect) {
        self.id = id
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityLabel(FanitoLocalization.string("Interactive history chart"))
    }

    required init?(coder: NSCoder) { fatalError() }

    func index(at point: CGPoint) -> Int {
        let position = point.x / step
        return (id == .gpu ? Int(position.rounded()) : Int(position)) - first
    }

    func update(monitor: SystemMonitor, cursor: CGPoint?, active: Bool, tip: ChartTooltipView) {
        let times = id == .gpu ? monitor.gpuHistoryDates : monitor.recentHistoryDates
        if id == .gpu { gpuSlots = max(2, Int((60 / monitor.samplingInterval).rounded())) }
        let changed = dates.last != times.last || dates.count != min(id == .gpu ? gpuSlots : slots, times.count)
        if changed {
            switch id {
            case .gpu:
                let end = min(monitor.gpuHistory.count, times.count)
                let range = max(0, end - gpuSlots)..<end
                primary = Array(monitor.gpuHistory[range])
                dates = Array(times[range])
            case .network, .storage:
                let a = id == .network ? monitor.downloadHistory : monitor.diskReadHistory
                let b = id == .network ? monitor.uploadHistory : monitor.diskWriteHistory
                let end = min(a.count, b.count, times.count)
                let range = max(0, end - slots)..<end
                primary = Array(a[range])
                secondary = Array(b[range])
                dates = Array(times[range])
            default:
                return
            }
        }

        let index: Int? = cursor.flatMap {
            let index = self.index(at: $0)
            return dates.indices.contains(index) ? index : nil
        }
        let motion = active && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if changed || index != hovered || motion != self.active {
            self.active = motion
            hovered = index
            needsDisplay = true
            slide()
        }
        guard let index, let clip = superview, let host = clip.superview else {
            tip.removeFromSuperview()
            return
        }
        let rows: [ChartTooltip.Row]
        let x: CGFloat
        if id == .gpu {
            rows = [.init(name: "GPU", value: primary[index].map(PanelFormat.percent) ?? "—")]
            x = CGFloat(first + index) * step
        } else {
            rows = [
                .init(name: FanitoLocalization.string(id == .network ? "Download" : "Read"), value: primary[index].map { PanelFormat.rate($0) } ?? "—"),
                .init(name: FanitoLocalization.string(id == .network ? "Upload" : "Write"), value: secondary[index].map { PanelFormat.rate($0) } ?? "—")
            ]
            x = (CGFloat(first + index) + 0.5) * step - (id == .storage ? 0.8 : 0)
        }
        tip.show(ChartTooltip(title: ChartTooltip.time(dates[index]), rows: rows), in: host,
                 at: CGPoint(x: x + clip.frame.minX, y: clip.frame.minY), width: bounds.width + clip.frame.minX)
        if tip.frame.minX < clip.frame.minX {
            tip.setFrameOrigin(NSPoint(x: clip.frame.minX, y: tip.frame.minY))
        }
    }

    private func slide() {
        layer?.removeAnimation(forKey: "slide")
        guard active, hovered == nil, dates.count > 1, let latest = dates.last else { return }
        let interval = min(max(latest.timeIntervalSince(dates[dates.count - 2]), 0.2), 3)
        let remaining = interval + min(0, latest.timeIntervalSinceNow)
        guard remaining > 0 else { return }
        let animation = CABasicAnimation(keyPath: "transform.translation.x")
        animation.fromValue = step * remaining / interval
        animation.toValue = 0
        animation.duration = remaining
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        layer?.add(animation, forKey: "slide")
    }

    override func draw(_ dirtyRect: NSRect) {
        switch id {
        case .gpu: drawGPU()
        case .network: drawNetwork()
        case .storage: drawDisk()
        default: break
        }
    }

    private func drawGPU() {
        let values = primary.compactMap { $0 }
        guard values.count > 1, let minValue = values.min(), let maxValue = values.max() else { return }
        let pad = (maxValue - minValue) * 0.15
        let range = max(0.001, maxValue - minValue + 2 * pad)
        func point(_ index: Int) -> CGPoint {
            CGPoint(x: CGFloat(first + index) * step,
                    y: 1 + (bounds.height - 2) * (1 - (values[index] - minValue + pad) / range))
        }
        let path = NSBezierPath()
        path.move(to: point(0))
        for index in values.indices.dropFirst() { path.line(to: point(index)) }
        path.lineWidth = 1.5
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        FanitoPalette.foreground.opacity(0.7).setStroke()
        path.stroke()
        path.line(to: CGPoint(x: bounds.width, y: bounds.height))
        path.line(to: CGPoint(x: point(0).x, y: bounds.height))
        FanitoPalette.foreground.opacity(0.07).setFill()
        path.fill()
        if let hovered {
            let p = point(hovered)
            FanitoPalette.foregroundTertiary.opacity(0.7).setFill()
            NSRect(x: p.x - 0.5, y: 0, width: 1, height: bounds.height).fill()
            FanitoPalette.foreground.opacity(0.9).setFill()
            NSBezierPath(ovalIn: NSRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6)).fill()
        }
    }

    private func drawNetwork() {
        for column in 0..<slots {
            let index = column - first
            let lit = index == hovered
            let dim = hovered != nil && !lit ? 0.45 : 1.0
            let x = (CGFloat(column) + 0.5) * step
            for row in 0..<2 {
                guard let rate = index < 0 ? 0 : (row == 0 ? primary[index] : secondary[index]) else { continue }
                if rate < 1_000 {
                    (lit ? FanitoPalette.foreground.opacity(0.32) : FanitoPalette.track).setFill()
                } else {
                    let level = min(1, log10(rate / 1_000) / log10(50_000.0))
                    let base = row == 0 ? 0.75 : 0.55
                    FanitoPalette.foreground.opacity(lit ? 1 : (0.25 + base * level) * dim).setFill()
                }
                NSBezierPath(ovalIn: NSRect(x: x - 2.25, y: row == 0 ? 3.75 : 15.75, width: 4.5, height: 4.5)).fill()
            }
        }
    }

    private func drawDisk() {
        let top = max(1_000_000, primary.compactMap { $0 }.max() ?? 0, secondary.compactMap { $0 }.max() ?? 0)
        let width = max(1, step - 1.6)
        for index in dates.indices {
            let lit = index == hovered
            let dim = hovered != nil && !lit ? 0.45 : 1.0
            let x = CGFloat(first + index) * step
            if let read = primary[index] {
                let up = max(1, read / top * 12)
                FanitoPalette.foreground.opacity(lit ? 1 : 0.72 * dim).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 13 - up, width: width, height: up), xRadius: 1, yRadius: 1).fill()
            }
            if let write = secondary[index] {
                let down = max(1, write / top * (bounds.height - 14))
                FanitoPalette.foreground.opacity(lit ? 0.6 : 0.32 * dim).setFill()
                NSBezierPath(roundedRect: NSRect(x: x, y: 14, width: width, height: down), xRadius: 1, yRadius: 1).fill()
            }
        }
    }
}

/// 小图共用的浮层，标题可以是时间、状态或汇总值。
struct ChartTooltip: Equatable {
    struct Row: Equatable {
        let name: String
        let value: String
        var isEmphasized = false
        /// 数值的颜色，nil 用主色
        var tint: NSColor?
        var iconPath: String?
        /// 应用行：和上面的读数隔一条线，名字左边留图标位，过长时截断
        var isApp = false
    }

    var title: String?
    let rows: [Row]
    /// 行下面的一段说明，超出宽度自动换行
    var note: String?

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().second().locale(FanitoLocalization.currentLanguage.locale))
    }
}

final class ChartTooltipView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    static let fill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.2, green: 0.2, blue: 0.24, alpha: 0.94)
            : NSColor.white.withAlphaComponent(0.96)
    }

    private var model: ChartTooltip?
    private let font = NSFont.fanitoDigits(ofSize: 10.5, weight: .regular)
    private let bold = NSFont.fanitoDigits(ofSize: 10.5, weight: .semibold)
    private static let noteWidth: CGFloat = 232
    private static let appNameWidth: CGFloat = 120
    private static let appIndent: CGFloat = 16
    private static var icons: [String: NSImage] = [:]

    private static func icon(_ path: String) -> NSImage {
        if let cached = icons[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        icons[path] = image
        return image
    }

    private func nameWidth(_ row: ChartTooltip.Row) -> CGFloat {
        let width = ceil(row.name.size(withAttributes: [.font: font]).width)
        return row.isApp ? Self.appIndent + min(Self.appNameWidth, width) : width
    }

    func show(_ tooltip: ChartTooltip?, in view: NSView, at point: CGPoint, width: CGFloat) {
        guard let tooltip else {
            removeFromSuperview()
            return
        }
        if superview !== view {
            removeFromSuperview()
            wantsLayer = true
            view.addSubview(self, positioned: .above, relativeTo: nil)
            layer?.zPosition = 100
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.25
            layer?.shadowRadius = 6
            layer?.shadowOffset = CGSize(width: 0, height: 3)
        }
        if tooltip != model {
            model = tooltip
            let titleWidth = (tooltip.title ?? "").size(withAttributes: [.font: font]).width
            let rowWidth = tooltip.rows.map {
                nameWidth($0) + 8 + $0.value.size(withAttributes: [.font: bold]).width
            }.max() ?? 0
            let note = tooltip.note.map {
                ($0 as NSString).boundingRect(with: NSSize(width: Self.noteWidth, height: .greatestFiniteMagnitude),
                                              options: .usesLineFragmentOrigin, attributes: [.font: font]).size
            } ?? .zero
            let count = tooltip.rows.count + (tooltip.title == nil ? 0 : 1)
            setFrameSize(NSSize(width: max(104, ceil(max(titleWidth, rowWidth, note.width)) + 16),
                                height: CGFloat(count * 15 + 10) + (tooltip.note == nil ? 0 : ceil(note.height) + 2)
                                    + (tooltip.rows.contains(where: \.isApp) ? 7 : 0)))
            needsDisplay = true
        }
        let x = min(max(point.x - bounds.width / 2, 0), max(0, width - bounds.width))
        setFrameOrigin(CGPoint(x: x, y: point.y - bounds.height - 4))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let model else { return }
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 8, yRadius: 8)
        Self.fill.setFill()
        bg.fill()
        FanitoPalette.panelLine.setStroke()
        bg.lineWidth = 0.5
        bg.stroke()
        var y: CGFloat = 6
        func label(_ text: String, highlighted: Bool) {
            text.draw(at: NSPoint(x: 8, y: y), withAttributes: [
                .font: font, .foregroundColor: highlighted ? FanitoPalette.foreground : FanitoPalette.foregroundSecondary
            ])
        }
        if let title = model.title {
            label(title, highlighted: false)
            y += 15
        }
        var divided = false
        for row in model.rows {
            if row.isApp {
                if !divided {
                    FanitoPalette.track.setFill()
                    NSRect(x: 8, y: y + 3, width: bounds.width - 16, height: 0.5).fill()
                    y += 7
                    divided = true
                }
                if let path = row.iconPath {
                    Self.icon(path).draw(in: NSRect(x: 7, y: y, width: 13, height: 13), from: .zero, operation: .sourceOver,
                                         fraction: 1, respectFlipped: true, hints: nil)
                }
                let style = NSMutableParagraphStyle()
                style.lineBreakMode = .byTruncatingTail
                (row.name as NSString).draw(
                    in: NSRect(x: 8 + Self.appIndent, y: y, width: nameWidth(row) - Self.appIndent + 1, height: 15),
                    withAttributes: [.font: font, .foregroundColor: FanitoPalette.foregroundSecondary, .paragraphStyle: style]
                )
            } else {
                label(row.name, highlighted: row.isEmphasized)
            }
            let x = bounds.width - 8 - row.value.size(withAttributes: [.font: bold]).width
            row.value.draw(at: NSPoint(x: x, y: y), withAttributes: [.font: bold, .foregroundColor: row.tint ?? FanitoPalette.foreground])
            y += 15
        }
        if let note = model.note {
            (note as NSString).draw(with: NSRect(x: 8, y: y + 1, width: bounds.width - 16, height: bounds.height - y - 1),
                                    options: .usesLineFragmentOrigin,
                                    attributes: [.font: font, .foregroundColor: FanitoPalette.foregroundSecondary])
        }
    }
}
