import AppKit
import SwiftUI

struct MenuBarStatusLabel: View {
    /// 只读数据，不订阅：面板关着时它不通知界面
    let monitor: SystemMonitor
    /// 每次采样都刷新
    @ObservedObject var feed: SystemSampleFeed
    @AppStorage(PreferenceKey.menuBarValue) private var shownValue = MenuBarValue.fanSpeed.rawValue
    @AppStorage(PreferenceKey.menuBarStyle) private var style = MenuBarDisplayStyle.iconValue.rawValue
    @AppStorage(PreferenceKey.menuBarFanValue) private var fanValue = MenuBarFanValue.fastest.rawValue
    @AppStorage(PreferenceKey.appLanguage) private var appLanguage = AppLanguage.english.rawValue

    @ObservedObject private var playback = MenuBarMotionPlayback.shared
    @State private var overlays = MenuBarStatusOverlays()

    var body: some View {
        let item = MenuBarStrip.Item(
            MenuBarValue(rawValue: shownValue) ?? .fanSpeed,
            style: MenuBarDisplayStyle(rawValue: style) ?? .iconValue,
            fanValue: MenuBarFanValue(rawValue: fanValue) ?? .fastest,
            monitor: monitor,
            language: AppLanguage(rawValue: appLanguage) ?? .english
        )
        let renderer = MenuBarGraphRenderer(item: item)
        renderer.label(includesFanIcon: false)
            .onAppear { overlays.update(renderer, isPaused: playback.isPaused) }
            .onChange(of: item) { overlays.update(renderer, isPaused: playback.isPaused) }
            .onChange(of: playback.isPaused) { overlays.update(renderer, isPaused: playback.isPaused) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
                overlays.update(renderer, isPaused: playback.isPaused)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeScreenNotification)) { notification in
                if overlays.ownsButton(in: notification.object as? NSWindow) {
                    overlays.update(renderer, isPaused: playback.isPaused)
                }
            }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification)) { _ in
                overlays.update(renderer, isPaused: playback.isPaused)
            }
            .onDisappear { overlays.removeAll() }
            .fanitoAnimation(value: shownValue)
            .fanitoAnimation(value: style)
    }
}

/// 菜单栏里的一项：风扇图标（或小图表）加一个数值；设置页的预览也用它
struct MenuBarStrip: View {
    struct Item: Equatable {
        let name: String
        let value: String
        let style: MenuBarDisplayStyle
        let graph: [Double]
        /// 显示图标时风扇按实际转速转；其余样式为 nil
        let fanTurnsPerSecond: Double?

        init(
            _ shown: MenuBarValue, style: MenuBarDisplayStyle, fanValue: MenuBarFanValue,
            monitor: SystemMonitor, language: AppLanguage
        ) {
            let snapshot = monitor.snapshot
            let fanRPM = fanValue.rpm(snapshot.power.fans.map(\.revolutionsPerMinute))
            name = shown.title(language: language)
            value = Self.text(shown, snapshot: snapshot, fanRPM: fanRPM, showsUnit: style == .value)
            self.style = style
            graph = style.showsGraph ? Self.history(shown, fanValue: fanValue, monitor: monitor) : []
            fanTurnsPerSecond = style.showsIcon ? MenuBarFanSpeed.turnsPerSecond(rpm: fanRPM ?? 0) : nil
        }

        /// 转速只在「只显示数值」时带上 rpm，其余有图标或图表说明是什么
        private static func text(_ shown: MenuBarValue, snapshot: SystemSnapshot, fanRPM: Double?, showsUnit: Bool) -> String {
            switch shown {
            case .fanSpeed: fanRPM.map { "\(Int($0.rounded()))" + (showsUnit ? " rpm" : "") } ?? "—"
            case .power: snapshot.power.systemLoadWatts.map { "\(Int($0.rounded())) W" } ?? "—"
            case .temperature: hotterChip(snapshot.power.cpuTemperatureCelsius, snapshot.power.gpuTemperatureCelsius)
                .map { "\(Int($0.rounded()))°" } ?? "—"
            }
        }

        private static func history(_ shown: MenuBarValue, fanValue: MenuBarFanValue, monitor: SystemMonitor) -> [Double] {
            switch shown {
            case .fanSpeed: monitor.thermalHistory.compactMap { fanValue.rpm($0.fanRPM) }
            case .power: monitor.powerHistory
            case .temperature: monitor.thermalHistory.compactMap { hotterChip($0.cpu, $0.gpu) }
            }
        }

        /// 温度取 CPU、GPU 较高者，和强冷曲线用的温度来源一致
        private static func hotterChip(_ cpu: Double?, _ gpu: Double?) -> Double? {
            [cpu, gpu].compactMap { $0 }.max()
        }
    }

    let item: Item
    var playsFan = true

    @ObservedObject private var playback = MenuBarMotionPlayback.shared

    var body: some View {
        let renderer = MenuBarGraphRenderer(item: item)
        renderer.label(includesFanIcon: !playsFan)
            .overlay {
                if playsFan, let placement = renderer.fanPlacement {
                    MenuBarFanOverlay(placement: placement, isPaused: playback.isPaused)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

private struct MenuBarGraphRenderer {
    private static let graphSize = NSSize(width: 22, height: 12)
    private static let graphTextSpacing: CGFloat = 4
    private static let valueAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: NSColor.black,
    ]

    let size: NSSize
    let fanPlacement: MenuBarFanPlacement?
    let accessibilityLabel: String
    private let graph: [Double]?
    private let showsIcon: Bool
    private let graphicWidth: CGFloat
    private let text: String
    private let textSize: NSSize

    init(item: MenuBarStrip.Item) {
        graph = item.style.showsGraph ? item.graph : nil
        showsIcon = item.style.showsIcon
        graphicWidth = showsIcon ? MenuBarIcon.size.width : graph == nil ? 0 : Self.graphSize.width
        fanPlacement = item.fanTurnsPerSecond.map { .init(symbol: MenuBarIcon.fanSymbol, origin: 0, turnsPerSecond: $0) }
        text = item.value
        textSize = (text as NSString).size(withAttributes: Self.valueAttributes)
        accessibilityLabel = "\(item.name) \(item.value)"
        let width = graphicWidth + (graphicWidth > 0 ? Self.graphTextSpacing : 0) + textSize.width
        size = NSSize(width: max(1, ceil(width)), height: 16)
    }

    /// `includesFanIcon` 为 false 时风扇图标留空，由动画图层在原位置绘制
    func label(includesFanIcon: Bool) -> some View {
        let image = NSImage(size: size, flipped: false) { [self] bounds in
            if let graph {
                Self.drawGraph(graph, in: NSRect(
                    x: 0, y: bounds.midY - Self.graphSize.height / 2,
                    width: Self.graphSize.width, height: Self.graphSize.height
                ))
            } else if showsIcon, includesFanIcon || fanPlacement == nil {
                let icon = MenuBarIcon.image(symbol: MenuBarIcon.fanSymbol)
                icon.draw(in: NSRect(x: 0, y: bounds.midY - icon.size.height / 2,
                                     width: icon.size.width, height: icon.size.height))
            }
            let textX = graphicWidth > 0 ? graphicWidth + Self.graphTextSpacing : 0
            (text as NSString).draw(
                at: NSPoint(x: textX, y: floor(bounds.midY - textSize.height / 2)),
                withAttributes: Self.valueAttributes
            )
            return true
        }
        image.isTemplate = true
        return Image(nsImage: image)
            .renderingMode(.template)
            .accessibilityLabel(accessibilityLabel)
    }

    private static func drawGraph(_ source: [Double], in bounds: NSRect) {
        let values = Array(source.suffix(18))
        guard !values.isEmpty else { return }
        let minimum = values.min() ?? 0
        let maximum = values.max() ?? minimum
        let horizontalInset: CGFloat = 1
        let verticalInset: CGFloat = 1
        let drawingWidth = max(0, bounds.width - horizontalInset * 2)
        let drawingHeight = max(0, bounds.height - verticalInset * 2)
        let path = NSBezierPath()
        path.lineWidth = 1.2
        path.lineCapStyle = .round
        path.lineJoinStyle = .round

        for (index, value) in values.enumerated() {
            let fraction = maximum > minimum ? (value - minimum) / (maximum - minimum) : 0.5
            let x = bounds.minX + horizontalInset
                + drawingWidth * CGFloat(index) / CGFloat(max(1, values.count - 1))
            let y = bounds.minY + verticalInset + drawingHeight * CGFloat(fraction)
            let point = NSPoint(x: x, y: y)
            if index == 0 {
                path.move(to: point)
            } else {
                path.line(to: point)
            }
        }

        if values.count == 1 {
            path.line(to: NSPoint(x: bounds.maxX - horizontalInset, y: path.currentPoint.y))
        }
        NSColor.black.setStroke()
        path.stroke()
    }
}

// 菜单栏场景会把 SwiftUI 标签转成静态图片，只把动画放在状态栏窗口的图层上。
private final class MenuBarStatusOverlays {
    private weak var button: NSStatusBarButton?
    private var views: [ObjectIdentifier: MenuBarFanOverlayView] = [:]
    private var pendingUpdate: DispatchWorkItem?

    func ownsButton(in window: NSWindow?) -> Bool {
        guard let window else { return false }
        return button?.window === window
    }

    func update(_ renderer: MenuBarGraphRenderer, isPaused: Bool) {
        pendingUpdate?.cancel()
        // 标签尺寸由 SwiftUI 写进按钮，下一轮主线程再对齐图层。
        let work = DispatchWorkItem { [weak self] in
            self?.attach(renderer, isPaused: isPaused)
        }
        pendingUpdate = work
        DispatchQueue.main.async(execute: work)
    }

    func removeAll() {
        pendingUpdate?.cancel()
        pendingUpdate = nil
        views.values.forEach { $0.removeFromSuperview() }
        views.removeAll()
    }

    private func attach(_ renderer: MenuBarGraphRenderer, isPaused: Bool) {
        let attachedButton = button.flatMap { $0.window == nil ? nil : $0 }
        let button = attachedButton ?? NSApp.windows.lazy.compactMap { window in
            window.contentView.flatMap { Self.statusButton(in: $0) }
        }.first
        guard let button, let primary = button.window else { return }
        self.button = button
        guard renderer.fanPlacement != nil else {
            removeAll()
            return
        }

        // AppKit 为其他屏幕建立同类状态栏窗口。只给当前有屏幕的窗口挂图层。
        let roots: [NSView] = [button] + NSApp.windows.compactMap { window in
            guard window !== primary, type(of: window) == type(of: primary),
                  window.isVisible, window.screen != nil else { return nil }
            return window.contentView
        }
        let active = Set(roots.map(ObjectIdentifier.init))
        for key in views.keys where !active.contains(key) {
            views.removeValue(forKey: key)?.removeFromSuperview()
        }

        for root in roots {
            let key = ObjectIdentifier(root)
            let overlay: MenuBarFanOverlayView
            if let existing = views[key] {
                overlay = existing
            } else {
                overlay = MenuBarFanOverlayView()
                overlay.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
                root.addSubview(overlay, positioned: .above, relativeTo: nil)
                views[key] = overlay
            }
            let scale = root.window?.backingScaleFactor ?? 1
            overlay.frame = CGRect(
                x: ((root.bounds.midX - renderer.size.width / 2) * scale).rounded() / scale,
                y: ((root.bounds.midY - renderer.size.height / 2) * scale).rounded() / scale,
                width: renderer.size.width,
                height: renderer.size.height
            )
            // 承载按钮的原窗口随菜单栏焦点移动，其余窗口显示系统复制出来的菜单栏。
            let surface: MenuBarFanSurface = root === button && primary.screen != nil
                ? .activeMenuBar : .inactiveMenuBar
            overlay.update(renderer.fanPlacement, isPaused: isPaused, surface: surface)
        }
    }

    private static func statusButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        return view.subviews.lazy.compactMap { statusButton(in: $0) }.first
    }
}
