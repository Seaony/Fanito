import AppKit

/// 电源区块：电脑画成一个黑洞，周围是按开普勒速度绕圈的粒子盘，远侧被引力透镜弯到黑洞上方。
/// 适配器（放电时是电池）送来的能量是吸积流，越落越快、被拉成长丝后顺着盘的转向并进去；充电时一束绿色细丝喷向电池。
/// 盘的转速和粒子数跟整机功耗走，流的粗细、丝数和流速跟各自的瓦数走。只在面板打开且没开「减弱动态效果」时逐帧绘制。
final class PowerFlowGraphic: NSView {
    /// 在区块里的位置：标题行以下整块
    static let frameInBlock = NSRect(x: 0, y: 24, width: 192, height: 44)
    override var isFlipped: Bool { true }

    // 区块坐标里的黑洞中心和比例；盘的长度单位是引力半径 M
    nonisolated private static let center = CGPoint(x: 96, y: 44)
    nonisolated private static let scale = 1.3
    nonisolated private static let inner = 6.0
    nonisolated private static let outer = 30.0
    private static let overflow: CGFloat = 10

    private let plug = NSImageView()
    private let labels = (0..<3).map { index in
        NumericLabel(font: .fanitoDigits(ofSize: index == 1 ? 11 : 10, weight: index == 1 ? .bold : .semibold))
    }
    private var state = FlowState()
    private var active = false
    private var link: CADisplayLink?
    private var lastTick: CFTimeInterval?
    private var pendingTime = 0.0
    private var clock = 0.0
    private var spin = 23.0
    private var phases: [String: Double] = [:]
    private var tilt: Double?
    private var tiltVelocity = 0.0
    /// 刚吞下一个应用时盘面亮一下，1 最亮，很快暗回去
    private var flare = 0.0
    private var metal: CAMetalLayer?
    private var scene = PowerFlowFrame()
    private var projection: DiskProjection?
    /// 鼠标位置（本视图坐标）。上下移动改变观察倾角，所以每次移动都要传进来，不等悬停格子变化
    var pointer: CGPoint? {
        didSet { if link == nil, oldValue != pointer { needsDisplay = true } }
    }
    var isAnimating: Bool { link != nil }
    /// 黑洞中心（本视图坐标）
    static let hole = CGPoint(x: center.x, y: center.y - frameInBlock.minY)

    func flash() { flare = 1 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // 画布比视图上下各高出 overflow，居中摆放，黑洞的光晕伸出区块时不被切出硬边
        layerContentsPlacement = .center
        clipsToBounds = false
        plug.image = Self.plugImage
        addSubview(plug)
        labels.forEach(addSubview)
        // 光线表要积分上千条光线，先在后台算好，打开面板时不卡
        Task.detached(priority: .utility) { _ = BlackHoleLens.shared }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncLink()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func update(power: PowerUsage, cursor: CGPoint?, active: Bool, tip: ChartTooltipView) {
        let battery = power.batteryWatts ?? 0
        state = FlowState(system: max(0, power.systemLoadWatts ?? 0), adapter: power.adapterInputWatts.map { max(0, $0) },
                          battery: battery, percent: power.batteryPercent, plugged: power.isExternalPowerConnected)
        let hasBattery = state.hasBattery
        let count = hasBattery ? 3 : 2
        let hovered = cursor.map { min(count - 1, max(0, Int($0.x / bounds.width * CGFloat(count)))) }
        state.hovered = hovered
        pointer = cursor
        let plugged = state.plugged
        let charging = state.charging
        let draining = state.draining
        let values = [
            hasBattery && plugged ? Self.watts(power.adapterInputWatts) : "",
            Self.watts(power.systemLoadWatts), (charging ? "+" : "") + Self.watts(abs(battery))
        ]
        // 区块坐标：插头和电池的读数在两侧，整机功耗在黑洞正下方
        let centers = [CGPoint(x: 19, y: 52.5), CGPoint(x: 96, y: 62.3), CGPoint(x: 172, y: 52.5)]
        for i in 0..<3 {
            let enabled = i == 0 ? plugged : charging || draining
            let color = enabled ? FanitoPalette.foregroundSecondary : FanitoPalette.foregroundQuaternary
            let textColor = i == 2 && charging ? NSColor.systemGreen :
                i == 2 && plugged && draining ? FanitoPalette.red : i == 1 || hovered == i ? FanitoPalette.foreground : color
            labels[i].setNumericText(values[i], color: textColor)
            labels[i].setFrameOrigin(NSPoint(x: centers[i].x - labels[i].frame.width / 2,
                                             y: centers[i].y - Self.frameInBlock.minY - labels[i].frame.height / 2))
        }
        labels[2].isHidden = !hasBattery
        plug.image = plugged ? Self.plugImage : Self.unpluggedImage
        plug.contentTintColor = hovered == 0 ? FanitoPalette.foreground :
            plugged ? FanitoPalette.foregroundSecondary : FanitoPalette.foregroundQuaternary
        let size = plug.image?.size ?? .zero
        plug.frame = NSRect(x: 19 - size.width / 2, y: 39 - Self.frameInBlock.minY - size.height / 2,
                            width: size.width, height: size.height)
        self.active = active
        syncLink()
        if !active {
            scene = PowerFlowFrame()
            projection = nil
            layer?.contents = nil
            tip.removeFromSuperview()
            return
        }
        needsDisplay = true
        if let hovered {
            let x = (CGFloat(hovered) + 0.5) / CGFloat(count) * bounds.width
            // 和其他区块的浮层同一高度：区块 y = 33 处
            tip.show(powerTooltip(power, emphasized: hovered), in: self, at: CGPoint(x: x, y: 33 - Self.frameInBlock.minY),
                     width: bounds.width)
        } else {
            tip.removeFromSuperview()
        }
    }

    // MARK: - 逐帧驱动

    private func syncLink() {
        let run = active && window != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if run, link == nil {
            let link = displayLink(target: self, selector: #selector(tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 30, preferred: 30)
            link.add(to: .main, forMode: .common)
            self.link = link
            lastTick = nil
        } else if !run, let link {
            // 显示链接会强引用 target，不在窗口里或停下时必须作废，否则视图永远不释放
            link.invalidate()
            self.link = nil
            metal?.removeFromSuperlayer()
            metal = nil
        }
    }

    @objc private func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        if let lastTick { pendingTime += min(0.05, now - lastTick) }
        lastTick = now
        // Metal 画面直接出帧。走 needsDisplay 会让整个窗口每帧都过一遍布局、重画和提交
        if metal != nil { renderFrame() } else { needsDisplay = true }
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() { renderFrame() }

    private func renderFrame() {
        guard active, let layer, !bounds.isEmpty else { return }
        let dt = pendingTime
        pendingTime = 0
        scene.marks.removeAll(keepingCapacity: true)
        scene.points.removeAll(keepingCapacity: true)
        scene.batches.removeAll(keepingCapacity: true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            drawScene(Style(dark: effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua), dt: dt)
        }
        let scale = window?.backingScaleFactor ?? 2
        let rect = bounds.insetBy(dx: 0, dy: -Self.overflow)
        let size = CGSize(width: (rect.width * scale).rounded(), height: (rect.height * scale).rounded())
        if link != nil, let renderer = PowerFlowRenderer.shared {
            let surface = metal ?? CAMetalLayer()
            if metal == nil {
                surface.device = renderer.device
                surface.isOpaque = false
                surface.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
                layer.insertSublayer(surface, at: 0)
                metal = surface
            }
            if surface.frame != rect { surface.frame = rect }
            if surface.contentsScale != scale { surface.contentsScale = scale }
            if surface.drawableSize != size { surface.drawableSize = size }
            if let drawable = surface.nextDrawable(),
               let command = renderer.render(scene, into: drawable.texture, scale: scale, originY: Self.originY) {
                if layer.contents != nil { layer.contents = nil }
                command.present(drawable)
                command.commit()
                return
            }
        }
        metal?.removeFromSuperlayer()
        metal = nil
        showBitmap()
    }

    private static let originY = frameInBlock.minY - overflow

    func showBitmap() {
        guard active else { return }
        let scale = window?.backingScaleFactor ?? 2
        layer?.contentsScale = scale
        layer?.contents = scene.bitmap(width: Int((bounds.width * scale).rounded()),
                                       height: Int(((bounds.height + 2 * Self.overflow) * scale).rounded()),
                                       scale: scale, originY: Self.originY)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    // MARK: - 画面

    private func drawScene(_ style: Style, dt: Double) {
        scene.blend(additive: style.dark)
        let lens = BlackHoleLens.shared
        let s = state
        let rs = Self.rate(s.system)
        clock += dt
        // 倾角：鼠标越往上越接近侧视，越往下越接近俯视
        let target = pointer.map { Self.lerp(0.05, 0.27, Self.clamp((Double($0.y + Self.frameInBlock.minY) - 30) / 30, 0, 1)) } ?? 0.17
        let ci = stepTilt(toward: target, dt: dt)
        let si = (1 - ci * ci).squareRoot()
        // 内圈转一圈的时间跟整机功耗走，外圈按开普勒定律更慢
        let period = 2 * Double.pi * Self.inner * Self.scale / (Self.speed(s.system) * 0.55)
        spin += dt * 2 * .pi / period / Self.omega(Self.inner)
        flare = flare < 0.01 ? 0 : flare * pow(0.06, dt)
        if style.dark { scene.halo(Self.center, 30, style.ink.opacity(0.06 + 0.1 * rs)) }
        if flare > 0 { scene.halo(Self.center, 26, style.ink.opacity((style.dark ? 0.6 : 0.3) * flare)) }

        // 吸积流并入盘上物质运动方向一致的地方：适配器从左前方（那里向右走），电池从右后方（那里向左走）
        var inflows: [(end: CGPoint, rate: Double)] = []
        // 适配器功率是单独一项遥测，可能读不到；读不到不能当成 0，接着电就照样画，粗细按整机功耗加充电功率估
        let adapterWatts = s.adapter ?? s.system + max(0, s.battery)
        let inflowWatts = s.plugged ? (s.hasBattery ? adapterWatts : s.system) : 0
        if inflowWatts > 0 {
            let track = inflowTrack(from: CGPoint(x: 27.5, y: 39), azimuths: (.pi + 0.75, .pi + 1.55), ci: ci, si: si, lens: lens)
            inflows.append((track.end, drawStream(style, key: "in", track: track, watts: inflowWatts, accelerate: true, dt: dt,
                                                  width: Self.spindle)))
        }
        if s.hasBattery, s.draining {
            let track = inflowTrack(from: CGPoint(x: 163.5, y: 39), azimuths: (0.3, 1.15), ci: ci, si: si, lens: lens)
            inflows.append((track.end, drawStream(style, key: "battery", track: track, watts: -s.battery, accelerate: true, dt: dt,
                                                  width: Self.spindle)))
        }
        drawDisk(style, lens: lens, ci: ci, si: si, rs: rs)
        for inflow in inflows { hotspot(style, inflow.end, rate: inflow.rate, green: false) }
        if s.hasBattery, s.charging {
            // 和吸积流成镜像：从黑洞抽出一根细线，中段摊开，再收进电池；路径更长，粒子加倍才不显得稀
            let base = CGPoint(x: Self.center.x, y: Self.center.y - BlackHoleLens.shadowRadius * Self.scale - 0.6)
            let jet = Track(Self.bezier(base, CGPoint(x: 98, y: 31), CGPoint(x: 138, y: 28.5), CGPoint(x: 163.5, y: 37), 40))
            let r = drawStream(style, key: "jet", track: jet, watts: s.battery, accelerate: false, green: true, density: 2, dt: dt) {
                min(Self.spindle(1 - $0, $1), 3.2)
            }
            scene.halo(base, 3 + 2 * r, style.green.opacity((0.3 + 0.3 * r) * style.gain))
            hotspot(style, CGPoint(x: 164, y: 38), rate: r, green: true)
        }
        drawBattery(style)
    }

    private func stepTilt(toward target: Double, dt: Double) -> Double {
        guard var value = tilt, link != nil else {
            tilt = target
            tiltVelocity = 0
            return target
        }
        let steps = max(1, Int((dt * 240).rounded(.up)))
        let h = dt / Double(steps)
        for _ in 0..<steps {
            tiltVelocity += (40 * (target - value) - 12 * tiltVelocity) * h
            value += tiltVelocity * h
        }
        // 弹簧只会无限逼近目标；停稳后吸到目标值，盘面投影缓存才能命中
        if abs(target - value) < 1e-4, abs(tiltVelocity) < 1e-3 {
            value = target
            tiltVelocity = 0
        }
        tilt = value
        return value
    }

    /// 粒子盘：每颗粒子按开普勒速度绕圈，拖一段轨道弧；转到背面时被透镜弯到黑洞上方，靠近我们的一侧更亮
    private func drawDisk(_ style: Style, lens: BlackHoleLens, ci: Double, si: Double, rs: Double) {
        let radius = BlackHoleLens.shadowRadius * Self.scale
        let shadow = CGRect(x: Self.center.x - radius, y: Self.center.y - radius, width: radius * 2, height: radius * 2)
        scene.blend(additive: false)
        scene.rect(shadow, radius: radius, color: style.dark ? SIMD4(0, 0, 0, 0.92) : SIMD4(12/255, 12/255, 16/255, 0.94))
        scene.rect(shadow, radius: radius, border: 0.4 + 0.5 * flare, color: SIMD4(1, 1, 1, Float(min(1, 0.45 + 0.4 * rs + flare))))
        scene.blend(additive: style.dark)
        let levels = 6
        if projection?.ci != ci { projection = DiskProjection(ci: ci, si: si, lens: lens) }
        guard let projection else { return }
        // 每段弧先取 3 个点（2 段）。被透镜拉长的弧（侧视时绕过阴影上下的那些）再按每段不超过 2 pt 加密，
        // 不然会折成多边形；2 pt 的弦在最内圈上只偏离真圆弧约 0.06 pt
        var points = [CGPoint](repeating: .zero, count: 13)
        let glow = 1 + 1.6 * flare
        func addArc(_ seed: Seed, head: Double, span: Double, secondary: Bool, boost: Double) {
            func fill(_ segments: Int) -> Double {
                var x = 0.0
                for q in 0...segments {
                    let image = projection.image(seed, azimuth: head - span * (1 - Double(q) / Double(segments)), secondary: secondary)
                    points[q] = Self.screen(image)
                    x = image.x
                }
                return x
            }
            var segments = 2
            var x = fill(segments)
            let length = hypot(points[1].x - points[0].x, points[1].y - points[0].y) + hypot(points[2].x - points[1].x, points[2].y - points[1].y)
            if length > 4 {
                segments = min(12, Int((length / 2).rounded(.up)))
                x = fill(segments)
            }
            let alpha = Self.clamp(seed.brightness * Self.beam(seed.radius, x, si) * boost * glow, 0, 0.999)
            let lit = hypot(points[segments].x - Self.center.x, points[segments].y - Self.center.y) < radius
            let level = Double(Int(alpha * Double(levels)))
            // 独立混合的拖尾比原先合并描边更亮，尤其是阴影前重叠的那一圈。
            let opacity = (level + 0.5) / Double(levels) * (lit ? 0.65 : 0.82)
            let color = lit && !style.dark ? SIMD4<Float>(repeating: 1).opacity(opacity)
                                          : style.ink.opacity(opacity * (style.dark ? 0.9 : 0.8))
            scene.stroke(points[0...segments], width: 0.22 + 0.3 * level / Double(levels), color: color)
        }
        let count = Int(Self.lerp(240, Double(Self.seeds.count), rs).rounded())
        for i in 0..<count {
            let seed = Self.seeds[i]
            let head = seed.azimuth + seed.omega * spin
            let span = seed.trail * (0.65 + 0.35 * rs)
            addArc(seed, head: head, span: span, secondary: false, boost: 0.55 + 0.45 * rs)
            if seed.radius < 16, i % 2 == 0 { addArc(seed, head: head, span: span, secondary: true, boost: 0.45) }
        }
    }

    /// 从图标出发的引入段 + 盘外沿的一段螺旋（按当前倾角投影），引入段顺着螺旋起点的切线接上
    private func inflowTrack(from: CGPoint, azimuths: (Double, Double), ci: Double, si: Double, lens: BlackHoleLens) -> Track {
        let spiral = (0...22).map { q -> CGPoint in
            let f = Double(q) / 22
            return Self.screen(lens.image(radius: Self.lerp(Self.outer + 9, Self.outer - 7, f),
                                          azimuth: Self.lerp(azimuths.0, azimuths.1, f), cos: ci, sin: si))
        }
        let s0 = spiral[0]
        let s1 = spiral[1]
        let d = max(hypot(s1.x - s0.x, s1.y - s0.y), 0.001)
        let gap = hypot(s0.x - from.x, s0.y - from.y) * 0.4
        let lead = Self.bezier(from, CGPoint(x: from.x + (s0.x >= from.x ? gap : -gap), y: from.y),
                               CGPoint(x: s0.x - (s1.x - s0.x) / d * gap, y: s0.y - (s1.y - s0.y) / d * gap), s0, 16)
        return Track(lead + spiral.dropFirst())
    }

    /// 潮汐细丝：一束细丝沿路径流动。accelerate 为真时越落越快、越到后面拉得越长；否则反过来
    @discardableResult
    private func drawStream(_ style: Style, key: String, track: Track, watts: Double, accelerate: Bool,
                            green: Bool = false, density: Double = 1, dt: Double, width: (Double, Double) -> Double) -> Double {
        let r = Self.rate(watts)
        let length = Double(track.length)
        guard length > 1 else { return r }
        let phase = (phases[key] ?? 23) + dt * Self.speed(watts) * 0.75 / length
        phases[key] = phase
        let color = green ? style.green : style.ink
        scene.stroke(track.points[...], width: 1.2 + 2 * r, color: color.opacity((green ? 0.06 : 0.045) * style.gain))
        let count = Int(Self.clamp((22 + watts * 2.2) * (length / 60) * density, 22, 420).rounded())
        let levels = 8
        var points = [CGPoint](repeating: .zero, count: 4)
        for i in 0..<count {
            let grain = Self.grains[i]
            let pace = grain.pace
            let p = Self.fract(phase * pace + grain.offset)
            let eased = accelerate ? (p + 1.6 * p * p) / 2.6 : 1 - ((1 - p) + 1.6 * (1 - p) * (1 - p)) / 2.6
            let s = eased * length
            let u = s / length
            let stretch = accelerate ? u * u : (1 - u) * (1 - u)
            let tail = (2 + (3 + 9 * r) * stretch) * pace
            let fade = Self.smooth(0, 0.16, p) * Self.smooth(1, 0.86, p)
            let alpha = grain.alpha * fade * (green ? 1.45 : 1)
            guard alpha >= 0.02 else { continue }
            let level = min(levels - 1, Int(alpha * (style.dark ? 0.85 : 0.75) * Double(levels)))
            // 每颗 4 个点就够：拖尾最长约 14 pt，沿路径弯得很缓
            for q in 0...3 {
                let along = max(0, s - tail * Double(3 - q) / 3)
                let sample = track.sample(along)
                let half = width(along / length, r)
                let offset = grain.lane * half + 0.25 * sin(along / length * 11 - clock * 2.3 + Double(i) * 1.7) * half
                points[q] = CGPoint(x: sample.point.x + sample.normal.dx * offset, y: sample.point.y + sample.normal.dy * offset)
            }
            let opacity = (Double(level) + 0.5) / Double(levels) * 0.82
            scene.stroke(points[...], width: grain.thick ? 0.325 : 0.215, color: color.opacity(opacity))
        }
        return r
    }

    /// 流撞到的地方有个热斑，微微闪动
    private func hotspot(_ style: Style, _ point: CGPoint, rate r: Double, green: Bool) {
        let flicker = 0.75 + 0.25 * sin(clock * 9.1) * sin(clock * 5.3 + 1)
        scene.halo(point, 3.2 + 2.6 * r, (green ? style.green : style.ink).opacity((0.25 + 0.4 * r) * flicker * style.gain))
    }

    /// 电池图标按真实电量填充，充电时填充变绿
    private func drawBattery(_ style: Style) {
        guard let percent = state.percent else { return }
        let color = (state.hovered == 2 ? FanitoPalette.foreground :
            state.charging || state.draining ? FanitoPalette.foregroundSecondary : FanitoPalette.foregroundQuaternary).rgba
        scene.blend(additive: false)
        scene.rect(CGRect(x: 165.4, y: 35.6, width: 12.6, height: 6.8), radius: 2, border: 1, color: color)
        scene.rect(CGRect(x: 178.6, y: 37.65, width: 1.3, height: 2.7), radius: 0.65, color: color)
        let fill = 9.4 * Self.clamp(percent / 100, 0, 1)
        if fill > 0.2 {
            let width = max(fill, 1.2)
            scene.rect(CGRect(x: 167, y: 37.15, width: width, height: 3.7), radius: min(0.9, width / 2),
                       color: state.charging ? style.green.opacity(0.95) : color)
        }
    }

    // MARK: - 物理与小工具（纯计算，不碰界面）

    /// 开普勒角速度：越靠内转得越快
    nonisolated private static func omega(_ r: Double) -> Double { pow(r, -1.5) }
    /// 薄盘的辐射强度（Page–Thorne 的简化形式），峰值归一到 1
    nonisolated private static func emission(_ r: Double) -> Double { rawEmission(r) / emissionPeak }
    nonisolated private static func rawEmission(_ r: Double) -> Double { r <= inner ? 0 : pow(r, -3) * (1 - (inner / r).squareRoot()) }
    nonisolated private static let emissionPeak = stride(from: inner, to: outer, by: 0.01).map(rawEmission).max() ?? 1
    /// 多普勒增亮：真实是 4 次方，小区块里远离我们的一侧几乎看不见。降到 1.5 次方，再和「不转时」的亮度按 55:45 混合，
    /// 右边至少留左边约一半的亮度，仍看得出左边朝我们转来
    nonisolated private static func beam(_ r: Double, _ x: Double, _ si: Double) -> Double {
        let still = max(0, 1 - 3 / r)
        let shift = still.squareRoot() / (1 + omega(r) * x * si)
        return 0.55 * pow(still, 0.75) + 0.45 * pow(shift, 1.5)
    }
    /// 吸积流的半宽：从源头出来是一根细线，中段被潮汐力摊开，靠近终点又收成一线
    nonisolated private static func spindle(_ u: Double, _ r: Double) -> Double {
        0.35 + (1 + 4 * r) * pow(sin(.pi * pow(max(0, u), 0.75)), 1.3)
    }
    /// 流里每颗粒子固定不变的随机属性（所在的丝、快慢、起点、亮度、粗细），每帧直接取
    private static let grains: [(lane: Double, pace: Double, offset: Double, alpha: Double, thick: Bool)] = (0..<420).map { i in
        let n = Double(i)
        return ((hash(n * 1.31) * 2 - 1) * hash(n * 2.7 + 0.4).squareRoot(), 0.8 + 0.4 * hash(n * 3.9 + 0.2), hash(n * 5.3),
                0.18 + 0.5 * hash(n * 7.7), hash(n * 9.1) >= 0.5)
    }

    /// 盘上的粒子：半径按「亮度 × 面积」分布，越亮的地方越密
    private static let seeds: [Seed] = {
        let steps = 600
        var cdf = [0.0]
        for q in 1...steps {
            let r = inner + (Double(q) - 0.5) / Double(steps) * (outer - inner)
            cdf.append(cdf[q - 1] + pow(emission(r), 0.6) * r)
        }
        return (0..<900).map { i in
            let n = Double(i)
            let target = hash(n * 1.13 + 0.07) * cdf[steps]
            var q = 1
            while q < steps, cdf[q] < target { q += 1 }
            return Seed(radius: inner + (Double(q) - hash(n * 3.1)) / Double(steps) * (outer - inner), azimuth: hash(n * 7.7 + 0.3) * 2 * .pi)
        }
    }()

    private struct Seed {
        let radius: Double
        let azimuth: Double
        let omega: Double
        /// 拖尾的弧度：内圈转得快，拖尾更长
        let trail: Double
        let brightness: Double
        /// 在投影网格里的圈号和圈间插值比例
        let ring: Int
        let ringFraction: Double

        init(radius: Double, azimuth: Double) {
            self.radius = radius
            self.azimuth = azimuth
            omega = PowerFlowGraphic.omega(radius)
            trail = 0.06 + 0.42 * pow(PowerFlowGraphic.inner / radius, 1.2)
            brightness = 0.08 + 0.75 * PowerFlowGraphic.emission(radius).squareRoot()
            let f = (radius - PowerFlowGraphic.inner) / DiskProjection.ringStep
            ring = min(max(Int(f), 0), DiskProjection.rings - 2)
            ringFraction = f - Double(ring)
        }
    }

    /// 某个倾角下盘面网格（每 0.5 M 一圈、每圈 96 格）上各点的碰撞参数。倾角不变时每帧只在网格里插值，
    /// 省掉最贵的反余弦和查表。只缓存碰撞参数、方向按方位现算：侧视时远侧的像在很窄的方位里扫过很长一段，直接插屏幕坐标会折成多边形
    private struct DiskProjection {
        static let ringStep = 0.5
        static let rings = Int((outer - inner) / ringStep) + 1
        /// 次像只画 r < 16 的那几圈
        static let secondaryRings = Int((16 - inner) / ringStep) + 2
        static let columns = 96
        let ci: Double
        private let si: Double
        private var impacts: [Double] = []

        init(ci: Double, si: Double, lens: BlackHoleLens) {
            self.ci = ci
            self.si = si
            for secondary in [false, true] {
                for ring in 0..<(secondary ? Self.secondaryRings : Self.rings) {
                    let r = inner + Double(ring) * Self.ringStep
                    // 多存一列等于第 0 列，插值时不用取模
                    for column in 0...Self.columns {
                        impacts.append(lens.impact(radius: r, azimuth: Double(column) / Double(Self.columns) * 2 * .pi, sin: si,
                                                   secondary: secondary))
                    }
                }
            }
        }

        func image(_ seed: Seed, azimuth: Double, secondary: Bool) -> (x: Double, y: Double) {
            let x = fract(azimuth / (2 * .pi)) * Double(Self.columns)
            let column = min(Int(x), Self.columns - 1)
            let s = x - Double(column)
            let width = Self.columns + 1
            let a = (secondary ? Self.rings * width : 0) + seed.ring * width + column
            let b = a + width
            let impact = lerp(lerp(impacts[a], impacts[a + 1], s), lerp(impacts[b], impacts[b + 1], s), seed.ringFraction)
            return BlackHoleLens.project(impact: impact, azimuth: azimuth, cos: ci, sin: si, secondary: secondary)
        }
    }

    /// 功率换成 0…1 的档位：对数刻度，5 W 和 90 W 都分得开
    nonisolated private static func rate(_ watts: Double) -> Double { clamp(log1p(max(0, watts) / 4) / log1p(35), 0, 1) }
    /// 对应的流速（pt/s）
    nonisolated private static func speed(_ watts: Double) -> Double { 14 + rate(watts) * 86 }
    nonisolated private static func screen(_ image: (x: Double, y: Double)) -> CGPoint {
        CGPoint(x: center.x + image.x * scale, y: center.y - image.y * scale)
    }
    nonisolated private static func clamp(_ x: Double, _ low: Double, _ high: Double) -> Double { min(max(x, low), high) }
    nonisolated private static func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    nonisolated private static func fract(_ x: Double) -> Double { x - floor(x) }
    nonisolated private static func hash(_ n: Double) -> Double { fract(sin(n * 127.1 + 311.7) * 43758.5453) }
    nonisolated private static func smooth(_ e0: Double, _ e1: Double, _ x: Double) -> Double {
        let t = clamp((x - e0) / (e1 - e0), 0, 1)
        return t * t * (3 - 2 * t)
    }
    nonisolated private static func bezier(_ p0: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ p3: CGPoint, _ n: Int) -> [CGPoint] {
        (0...n).map { i in
            let u = CGFloat(i) / CGFloat(n)
            let m = 1 - u
            let a = m * m * m
            let b = 3 * m * m * u
            let c = 3 * m * u * u
            let d = u * u * u
            return CGPoint(x: a * p0.x + b * c1.x + c * c2.x + d * p3.x, y: a * p0.y + b * c1.y + c * c2.y + d * p3.y)
        }
    }

    private static let plugImage = NSImage(systemSymbolName: "powerplug.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))

    /// 系统没有划掉的插头，照 SF Symbols 的斜杠画：45° 居中，先抠出缝隙再画线。
    private static let unpluggedImage: NSImage? = plugImage.map { base in
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            guard let ctx = NSGraphicsContext.current?.cgContext else { return true }
            let half = rect.height / 2 - 0.8
            ctx.setLineCap(.round)
            for (width, mode) in [(3.0, CGBlendMode.clear), (1.2, .normal)] {
                ctx.setBlendMode(mode)
                ctx.setLineWidth(width)
                ctx.move(to: CGPoint(x: rect.midX - half, y: rect.midY + half))
                ctx.addLine(to: CGPoint(x: rect.midX + half, y: rect.midY - half))
                ctx.strokePath()
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func watts(_ value: Double?) -> String {
        value.map { String(format: "%.0f W", $0) } ?? "—"
    }

    /// 指到的功率项加亮，电池信息仅在内置电池可用时显示。
    func powerTooltip(_ power: PowerUsage, emphasized: Int) -> ChartTooltip {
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
        if let health = power.batteryHealthPercent {
            rows.append(.init(name: FanitoLocalization.string("Battery health"), value: PanelFormat.percent(health)))
        }
        if let cycles = power.cycleCount {
            rows.append(.init(name: FanitoLocalization.string("Cycle count"), value: String(cycles)))
        }
        return ChartTooltip(title: FanitoLocalization.string(status), rows: rows)
    }
}

private struct FlowState {
    var system = 0.0
    var adapter: Double?
    var battery = 0.0
    var percent: Double?
    var plugged = false
    var hovered: Int?
    var hasBattery: Bool { percent != nil }
    var charging: Bool { battery > 0.5 }
    var draining: Bool { battery < -0.5 }
}

/// 当前外观下解析好的颜色：深色用叠加发光，浅色用普通叠放并压低亮度
private struct Style {
    let dark: Bool
    let ink = FanitoPalette.foreground.rgba
    let green = NSColor.systemGreen.rgba
    var gain: CGFloat { dark ? 1 : 0.62 }
}

private extension NSColor {
    var rgba: SIMD4<Float> {
        let c = usingColorSpace(.sRGB) ?? .white
        return SIMD4(Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), Float(c.alphaComponent))
    }
}

private extension SIMD4 where Scalar == Float {
    func opacity(_ value: Double) -> Self { Self(x, y, z, Float(value)) }
}

/// 折线路径，按弧长取点和法线
private struct Track {
    let points: [CGPoint]
    private let cumulative: [CGFloat]
    /// 每段的单位法线，取点时不用再算三角函数
    private let normals: [CGVector]

    init(_ points: [CGPoint]) {
        self.points = points
        var total: CGFloat = 0
        var cumulative: [CGFloat] = [0]
        var normals: [CGVector] = []
        for i in points.indices.dropFirst() {
            let dx = points[i].x - points[i - 1].x
            let dy = points[i].y - points[i - 1].y
            let length = hypot(dx, dy)
            total += length
            cumulative.append(total)
            normals.append(length > 0 ? CGVector(dx: -dy / length, dy: dx / length) : CGVector(dx: 0, dy: 1))
        }
        self.cumulative = cumulative
        self.normals = normals
    }

    var length: CGFloat { cumulative.last ?? 0 }
    var end: CGPoint { points.last ?? .zero }

    func sample(_ distance: CGFloat) -> (point: CGPoint, normal: CGVector) {
        let s = min(max(distance, 0), length)
        var low = 0
        var high = points.count - 1
        while high - low > 1 {
            let mid = (low + high) / 2
            if cumulative[mid] < s { low = mid } else { high = mid }
        }
        let a = points[low]
        let b = points[high]
        let span = cumulative[high] - cumulative[low]
        let f = span > 0 ? (s - cumulative[low]) / span : 0
        return (CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), normals[low])
    }
}
