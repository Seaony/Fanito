import SwiftUI

/// 曲线编辑的纯计算，画布和编辑行共用。
enum FanCurveEditing {
    /// 控制点温度的可调范围：夹在相邻点之间，调整不会改变顺序。
    static func celsiusRange(in points: [FanCurvePoint], at index: Int) -> ClosedRange<Double> {
        let lower = index > 0 ? points[index - 1].celsius + 1 : FanCurveProfile.minimumCelsius
        let upper = index < points.count - 1 ? points[index + 1].celsius - 1 : FanCurveProfile.maximumCelsius
        return lower...max(lower, upper)
    }

    /// 改一个控制点的温度和转速，其余不动。
    static func replacing(_ id: UUID, celsius: Double, percent: Double, in curve: FanCurveProfile) -> FanCurveProfile {
        var next = curve
        if let index = next.points.firstIndex(where: { $0.id == id }) {
            next.points[index].celsius = celsius
            next.points[index].percent = percent
        }
        return next
    }

    /// 拖动时的整数温度：可以越过相邻点，但不会和别的点同温；落在占用的温度上就顺着方向跳到最近的空位。
    static func freeCelsius(requested: Double, current: Double, occupied: [Double]) -> Double {
        let minimum = FanCurveProfile.minimumCelsius
        let maximum = FanCurveProfile.maximumCelsius
        let target = min(max(requested.rounded(), minimum), maximum)
        let taken = Set(occupied.map { $0.rounded() })
        guard taken.contains(target) else { return target }
        let direction: Double = requested >= current ? 1 : -1
        for step in 1...Int(maximum - minimum) {
            for sign in [direction, -direction] {
                let candidate = target + sign * Double(step)
                if candidate >= minimum, candidate <= maximum, !taken.contains(candidate) { return candidate }
            }
        }
        return min(max(current.rounded(), minimum), maximum)
    }

    /// 某个百分比下每个风扇的目标转速，如「2400 · 2600 rpm」；读不到转速范围时为 nil。
    static func rpmText(forPercent percent: Double, fans: [FanUsage]) -> String? {
        let values = fans.compactMap { fan -> Int? in
            guard let minimum = fan.minimumRPM, let maximum = fan.maximumRPM else { return nil }
            return Int(FanController.rpm(forPercent: percent, minimumRPM: minimum, maximumRPM: maximum).rounded())
        }
        guard !values.isEmpty else { return nil }
        return values.map(String.init).joined(separator: " · ") + " rpm"
    }
}

/// 可拖动的温度曲线图：横轴温度，纵轴转速百分比。
struct FanCurveCanvas: View {
    let curve: FanCurveProfile
    @Binding var selectedPointID: UUID?
    /// 当前温度和它在曲线上对应的百分比。
    var current: (celsius: Double, percent: Double)?
    /// 提醒温度；曲线温度来源与提醒无关时为 nil，不画提醒区。
    var alertCelsius: Double?
    var onChange: (UUID, Double, Double) -> Void

    @FocusState private var focused: Bool
    @State private var draggingID: UUID?
    @State private var dragCelsius: Double?
    @State private var dragPercent: Double?
    @State private var grabOffset = CGSize.zero
    @State private var hoveringID: UUID?

    private static let space = "fanito.curveCanvas"
    private static let hitRadius: CGFloat = 14
    private static let left: CGFloat = 34
    private static let right: CGFloat = 8
    private static let top: CGFloat = 8
    private static let bottom: CGFloat = 24
    private let minC = FanCurveProfile.minimumCelsius
    private let maxC = FanCurveProfile.maximumCelsius

    private var sortedPoints: [FanCurvePoint] { curve.points.sorted { $0.celsius < $1.celsius } }

    /// 拖动中的点用临时值显示。
    private var displayPoints: [FanCurvePoint] {
        curve.points.map { point in
            guard point.id == draggingID, let dragCelsius, let dragPercent else { return point }
            return FanCurvePoint(id: point.id, celsius: dragCelsius, percent: dragPercent)
        }
        .sorted { $0.celsius < $1.celsius }
    }

    var body: some View {
        GeometryReader { geometry in
            let points = displayPoints
            let plot = CGRect(
                x: Self.left, y: Self.top,
                width: max(1, geometry.size.width - Self.left - Self.right),
                height: max(1, geometry.size.height - Self.top - Self.bottom)
            )
            ZStack(alignment: .topLeading) {
                chrome(plot)
                curveLayer(plot, points: points)
                if let current { nowMarker(current, plot: plot) }
                if let id = draggingID, let point = points.first(where: { $0.id == id }) {
                    dragLabel(point, plot: plot)
                }
                ForEach(Array(points.enumerated()), id: \.element.id) { index, point in
                    handle(point, index: index, plot: plot)
                }
            }
            .contentShape(Rectangle())
            .coordinateSpace(name: Self.space)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onTapGesture { focused = true }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow], phases: [.down, .repeat]) { press in
            guard let id = selectedPointID, let point = sortedPoints.first(where: { $0.id == id }) else {
                return .ignored
            }
            let step = press.modifiers.contains(.shift) ? 5.0 : 1.0
            switch press.key {
            case .leftArrow: nudge(point, celsius: -step)
            case .rightArrow: nudge(point, celsius: step)
            case .upArrow: nudge(point, percent: step)
            default: nudge(point, percent: -step)
            }
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(FanitoLocalization.string("Draggable temperature curve"))
        .accessibilityValue(FanitoLocalization.format("%d control points", curve.points.count))
    }

    // MARK: - 坐标换算

    private func position(_ celsius: Double, _ percent: Double, _ plot: CGRect) -> CGPoint {
        let tx = (min(max(celsius, minC), maxC) - minC) / (maxC - minC)
        let ty = min(max(percent, 0), 100) / 100
        return CGPoint(x: plot.minX + plot.width * tx, y: plot.maxY - plot.height * ty)
    }

    private func values(at location: CGPoint, _ plot: CGRect) -> (celsius: Double, percent: Double) {
        let tx = min(max(Double((location.x - plot.minX) / plot.width), 0), 1)
        let ty = min(max(Double((plot.maxY - location.y) / plot.height), 0), 1)
        return (minC + (maxC - minC) * tx, ty * 100)
    }

    // MARK: - 绘制

    private func chrome(_ plot: CGRect) -> some View {
        let alertX = position(alertCelsius ?? maxC, 0, plot).x
        let bandWidth = max(0, plot.maxX - alertX)
        return ZStack(alignment: .topLeading) {
            // 提醒温度右侧的提醒区
            if let alertCelsius, alertCelsius < maxC {
                Rectangle()
                    .fill(FanitoSettingsTheme.error.opacity(0.1))
                    .frame(width: bandWidth, height: plot.height)
                    .position(x: alertX + bandWidth / 2, y: plot.midY)
                Path { path in
                    path.move(to: CGPoint(x: alertX, y: plot.minY))
                    path.addLine(to: CGPoint(x: alertX, y: plot.maxY))
                }
                .stroke(FanitoSettingsTheme.error.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                Text(FanitoLocalization.format("CPU alert %d°", Int(alertCelsius.rounded())))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.error)
                    .fixedSize()
                    .position(x: alertX + bandWidth / 2, y: plot.maxY - 10)
            }
            Path { path in
                for percent in stride(from: 0.0, through: 100, by: 20) {
                    let y = position(minC, percent, plot).y
                    path.move(to: CGPoint(x: plot.minX, y: y))
                    path.addLine(to: CGPoint(x: plot.maxX, y: y))
                }
                for celsius in stride(from: minC, through: maxC, by: 10) {
                    let x = position(celsius, 0, plot).x
                    path.move(to: CGPoint(x: x, y: plot.minY))
                    path.addLine(to: CGPoint(x: x, y: plot.maxY))
                }
            }
            .stroke(FanitoSettingsTheme.separator, lineWidth: 1)
            ForEach(Array(stride(from: 0, through: 100, by: 20)), id: \.self) { percent in
                Text("\(percent)%")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .frame(width: Self.left - 4, alignment: .trailing)
                    .position(x: (Self.left - 4) / 2, y: position(minC, Double(percent), plot).y)
            }
            ForEach(Array(stride(from: 30, through: 100, by: 10)), id: \.self) { celsius in
                Text("\(celsius)°")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(FanitoSettingsTheme.secondaryText)
                    .position(x: position(Double(celsius), 0, plot).x, y: plot.maxY + Self.bottom / 2 + 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func curveLayer(_ plot: CGRect, points: [FanCurvePoint]) -> some View {
        let steps = 96
        let profile = TemperatureFanCurve(points: points)
        let samples = (0...steps).map { step -> CGPoint in
            let celsius = minC + (maxC - minC) * Double(step) / Double(steps)
            return position(celsius, profile.percent(at: celsius), plot)
        }
        return ZStack {
            Path { path in
                guard let first = samples.first, let last = samples.last else { return }
                path.move(to: CGPoint(x: first.x, y: plot.maxY))
                path.addLine(to: first)
                samples.dropFirst().forEach { path.addLine(to: $0) }
                path.addLine(to: CGPoint(x: last.x, y: plot.maxY))
                path.closeSubpath()
            }
            .fill(FanitoSettingsTheme.primaryText.opacity(0.07))
            Path { path in
                guard let first = samples.first else { return }
                path.move(to: first)
                samples.dropFirst().forEach { path.addLine(to: $0) }
            }
            .stroke(FanitoSettingsTheme.primaryText.opacity(0.95), style: StrokeStyle(lineWidth: 2, lineJoin: .round))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 当前温度的竖虚线和曲线上的绿点；读数文字放在图上方，不遮挡控制点。
    private func nowMarker(_ now: (celsius: Double, percent: Double), plot: CGRect) -> some View {
        let location = position(now.celsius, now.percent, plot)
        return ZStack {
            Path { path in
                path.move(to: CGPoint(x: location.x, y: plot.minY))
                path.addLine(to: CGPoint(x: location.x, y: plot.maxY))
            }
            .stroke(FanitoSettingsTheme.accent, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            Circle().fill(FanitoSettingsTheme.accent)
                .frame(width: 8, height: 8)
                .position(location)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func dragLabel(_ point: FanCurvePoint, plot: CGRect) -> some View {
        let location = position(point.celsius, point.percent, plot)
        return Text("\(Int(point.celsius.rounded()))° · \(Int(point.percent.rounded()))%")
            .font(.system(size: 10).monospacedDigit())
            .foregroundStyle(FanitoSettingsTheme.primaryText)
            .fixedSize()
            .padding(.horizontal, 8)
            .frame(height: 20)
            .fanitoCard(in: Capsule())
            .position(
                x: min(max(location.x, plot.minX + 30), plot.maxX - 30),
                y: point.percent > 85 ? location.y + 22 : location.y - 22
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func handle(_ point: FanCurvePoint, index: Int, plot: CGRect) -> some View {
        let isDragging = point.id == draggingID
        let isSelected = point.id == selectedPointID
        let dotSize: CGFloat = isDragging || point.id == hoveringID ? 11 : 10
        let summary = "\(Int(point.celsius.rounded()))°, \(Int(point.percent.rounded()))%"
        return ZStack {
            if isSelected {
                Circle().fill(FanitoSettingsTheme.primaryText.opacity(0.18)).frame(width: 22, height: 22)
            }
            Circle()
                .fill(FanitoSettingsTheme.primaryText.opacity(0.96))
                .overlay { Circle().strokeBorder(Color.black.opacity(0.35), lineWidth: 1) }
                .frame(width: dotSize, height: dotSize)
        }
        // 手势和悬停要放在 position 之前，否则命中区域会变成整个绘图区
        .frame(width: Self.hitRadius * 2, height: Self.hitRadius * 2)
        .contentShape(Circle())
        .gesture(dragGesture(for: point, plot: plot))
        .onHover { hoveringID = $0 ? point.id : nil }
        .fanitoCursor(.openHand)
        .help(summary)
        .accessibilityElement()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel(FanitoLocalization.format("Control point %d", index + 1))
        .accessibilityValue(summary)
        .accessibilityAction(named: Text(FanitoLocalization.string("Raise temperature"))) { nudge(point, celsius: 1) }
        .accessibilityAction(named: Text(FanitoLocalization.string("Lower temperature"))) { nudge(point, celsius: -1) }
        .accessibilityAction(named: Text(FanitoLocalization.string("Raise fan speed"))) { nudge(point, percent: 1) }
        .accessibilityAction(named: Text(FanitoLocalization.string("Lower fan speed"))) { nudge(point, percent: -1) }
        .position(position(point.celsius, point.percent, plot))
    }

    // MARK: - 交互

    private func dragGesture(for point: FanCurvePoint, plot: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
            .onChanged { value in
                if draggingID == nil {
                    let origin = position(point.celsius, point.percent, plot)
                    let distance = hypot(value.startLocation.x - origin.x, value.startLocation.y - origin.y)
                    guard distance <= Self.hitRadius else { return }
                    // 记下抓取位置，拖动时圆点不会跳到指针中心
                    grabOffset = CGSize(
                        width: value.startLocation.x - origin.x,
                        height: value.startLocation.y - origin.y
                    )
                    draggingID = point.id
                    selectedPointID = point.id
                    focused = true
                }
                guard draggingID == point.id else { return }
                let next = constrained(point, at: value.location, plot: plot)
                dragCelsius = next.celsius
                dragPercent = next.percent
            }
            .onEnded { value in
                guard draggingID == point.id else { return }
                let next = constrained(point, at: value.location, plot: plot)
                onChange(point.id, next.celsius, next.percent)
                draggingID = nil
                dragCelsius = nil
                dragPercent = nil
                grabOffset = .zero
            }
    }

    private func constrained(
        _ point: FanCurvePoint, at location: CGPoint, plot: CGRect
    ) -> (celsius: Double, percent: Double) {
        let center = CGPoint(x: location.x - grabOffset.width, y: location.y - grabOffset.height)
        let mapped = values(at: center, plot)
        let others = curve.points.filter { $0.id != point.id }.map(\.celsius)
        return (
            FanCurveEditing.freeCelsius(requested: mapped.celsius, current: point.celsius, occupied: others),
            min(max(mapped.percent.rounded(), 0), 100)
        )
    }

    /// 方向键和读屏微调：温度夹在相邻点之间，转速夹在 0…100。
    private func nudge(_ point: FanCurvePoint, celsius: Double = 0, percent: Double = 0) {
        let points = sortedPoints
        guard let index = points.firstIndex(where: { $0.id == point.id }) else { return }
        let range = FanCurveEditing.celsiusRange(in: points, at: index)
        let nextCelsius = min(max(point.celsius + celsius, range.lowerBound), range.upperBound)
        let nextPercent = min(max(point.percent + percent, 0), 100)
        guard nextCelsius != point.celsius || nextPercent != point.percent else { return }
        onChange(point.id, nextCelsius, nextPercent)
    }
}
