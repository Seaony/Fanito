import AppKit

/// 设置里的「历史」页。关着时只有一个开关。
final class HistorySettings: SettingsPage {
    private struct LayoutState: Equatable {
        let enabled: Bool
        let mode: HistoryLogMode
    }
    private var layoutState: LayoutState?
    private var status: HistoryStatusRow?
    private let toggle = FanitoSwitch(isOn: false) { UserDefaults.standard.set($0, forKey: PreferenceKey.historyLogEnabled) }

    override func didShow() { monitor.historyLog?.refreshStats() }

    override func refresh() {
        let defaults = UserDefaults.standard
        let state = LayoutState(enabled: defaults.bool(forKey: PreferenceKey.historyLogEnabled), mode: .read(from: defaults))
        toggle.state = state.enabled ? .on : .off
        if state != layoutState {
            layoutState = state
            rebuild(state)
        }
        if let log = monitor.historyLog { status?.update(log.stats, failure: log.failure) }
    }

    private func rebuild(_ state: LayoutState) {
        let row = FanitoSideRow(
            FanitoLocalization.string("Record history"),
            detail: FanitoLocalization.string("Logs temperatures, fan speeds, power and the busiest apps. Stays on this Mac."),
            control: toggle
        )
        guard state.enabled else {
            status = nil
            setSections([FanitoFormSection(rows: [row])])
            return
        }
        let status = HistoryStatusRow(open: { [weak self] in
            guard let url = self?.monitor.historyLog?.stats.latest else { return }
            NSWorkspace.shared.open(url)
        }, reveal: { [weak self] in
            guard let url = self?.monitor.historyLog?.stats.latest else { return }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        })
        self.status = status
        let tiles = HistoryModeTiles(selected: state.mode) { [weak self] in self?.choose($0) }
        let size = PanelFormat.fileSize(state.mode.estimatedBytes)
        tiles.setFooter(FanitoLocalization.format("Uses up to about %@", size))
        setSections([FanitoFormSection(rows: [row, status]), tiles])
    }

    private func choose(_ mode: HistoryLogMode) {
        guard mode != layoutState?.mode else { return }
        guard let window, let log = monitor.historyLog, log.mayDelete(under: mode) else {
            save(mode)
            return
        }
        let alert = NSAlert()
        alert.messageText = FanitoLocalization.format("Keep only the last %d days?", mode.days)
        alert.informativeText = FanitoLocalization.string("Older records will be deleted. This can't be undone.")
        alert.addButton(withTitle: FanitoLocalization.string("Cancel")).keyEquivalent = "\u{1b}"
        let change = alert.addButton(withTitle: FanitoLocalization.string("Delete and Change"))
        change.hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.save(mode) }
        }
    }

    private func save(_ mode: HistoryLogMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: PreferenceKey.historyLogMode)
    }
}

/// 记录状态、已有的天数和大小，以及打开文件的两个按钮
private final class HistoryStatusRow: NSView {
    override var isFlipped: Bool { true }
    private let dot = NSView(frame: NSRect(x: 0, y: 11, width: 6, height: 6))
    private let title = SettingsLabel("")
    private let detail = SettingsLabel("", size: 12, color: FanitoSettingsTheme.secondaryText)
    private let openButton: FanitoFlatButton
    private let revealButton: FanitoFlatButton
    private var failed = false

    init(open: @escaping () -> Void, reveal: @escaping () -> Void) {
        openButton = FanitoFlatButton(FanitoLocalization.string("Open as spreadsheet"), action: open)
        revealButton = FanitoFlatButton("", symbol: "folder", action: reveal)
        super.init(frame: NSRect(x: 0, y: 0, width: 572, height: 28))
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        let hint = FanitoLocalization.string("Show in Finder")
        revealButton.toolTip = hint
        revealButton.setAccessibilityLabel(hint)
        revealButton.setFrameOrigin(NSPoint(x: bounds.width - revealButton.frame.width, y: 0))
        openButton.setFrameOrigin(NSPoint(x: revealButton.frame.minX - 8 - openButton.frame.width, y: 0))
        detail.lineBreakMode = .byTruncatingTail
        for view in [dot, title, detail, openButton, revealButton] { addSubview(view) }
    }

    required init?(coder: NSCoder) { nil }

    func update(_ stats: HistoryLog.Stats, failure: String?) {
        failed = failure != nil
        title.stringValue = FanitoLocalization.string(failed ? "Couldn't save" : "Recording")
        title.sizeToFit()
        title.setFrameOrigin(NSPoint(x: 14 - title.alignmentRectInsets.left, y: (28 - title.frame.height) / 2))
        detail.stringValue = failure ?? (stats.days == 0 ? "" : FanitoLocalization.format("%d days", stats.days)
            // 刚开始只有几行，四舍五入成 0 KB 会像没写进去
            + " · " + PanelFormat.fileSize(max(1_000, stats.bytes)))
        detail.toolTip = failure
        let x = title.frame.maxX + 6
        detail.frame = NSRect(x: x, y: (28 - 15) / 2, width: openButton.frame.minX - 12 - x, height: 16)
        openButton.isEnabled = stats.latest != nil
        revealButton.isEnabled = stats.latest != nil
        openButton.needsLayout = true
        revealButton.needsLayout = true
        updateColors()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            dot.layer?.backgroundColor = (failed ? FanitoSettingsTheme.error : NSColor.systemGreen).cgColor
        }
    }
}

private final class HistoryModeTiles: SettingsSectionView {
    init(selected: HistoryLogMode, choose: @escaping (HistoryLogMode) -> Void) {
        super.init(title: FanitoLocalization.string("How to record"), card: ClearCard(frame: .zero))
        let width: CGFloat = (600 - 2 * 8) / 3
        let tiles = HistoryLogMode.allCases.map { mode in
            HistoryModeTile(mode: mode, selected: mode == selected, width: width) { choose(mode) }
        }
        let height = tiles.map(\.neededHeight).max() ?? 0
        for (index, tile) in tiles.enumerated() {
            tile.frame = NSRect(x: CGFloat(index) * (width + 8), y: 0, width: width, height: height)
            card.addSubview(tile)
        }
        card.frame.size = NSSize(width: 600, height: height)
    }

    required init?(coder: NSCoder) { nil }

    /// 三张小卡各有底色，外面不再套一层
    private final class ClearCard: SettingsCard {
        override func draw(_ dirtyRect: NSRect) {}
    }
}

private final class HistoryModeTile: SettingsButton {
    override var isFlipped: Bool { true }
    private let selected: Bool
    private let name, summary, schedule: NSAttributedString
    private let summaryHeight: CGFloat

    init(mode: HistoryLogMode, selected: Bool, width: CGFloat, action: @escaping () -> Void) {
        self.selected = selected
        let theme = FanitoSettingsTheme.self
        func text(_ string: String, _ font: NSFont, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
        }
        let (title, detail): (String, String) = switch mode {
        case .daily: (FanitoLocalization.string("Everyday"), FanitoLocalization.string("Leave it on all the time"))
        case .detailed: (FanitoLocalization.string("Troubleshooting"), FanitoLocalization.string("When the fans get loud or your Mac runs hot"))
        case .longTerm: (FanitoLocalization.string("Long term"), FanitoLocalization.string("Compare changes over months"))
        }
        let spec = FanitoLocalization.format("Every %d s · keep %d days", Int(mode.interval), mode.days)
        name = text(title, .fanito(ofSize: 13, weight: .semibold), theme.primaryText)
        summary = text(detail, .fanito(ofSize: 11, weight: .regular), theme.secondaryText)
        schedule = text(spec, .fanitoDigits(ofSize: 11, weight: .regular), theme.primaryText)
        summaryHeight = ceil(summary.boundingRect(with: NSSize(width: width - 28, height: .greatestFiniteMagnitude),
                                                  options: .usesLineFragmentOrigin).height)
        super.init("", font: .fanito(ofSize: 13, weight: .semibold), size: .zero, cornerRadius: 10, hoverOpacity: 0.05)
        onPress = action
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel([title, detail, spec].joined(separator: ", "))
        setAccessibilityValue(selected)
    }

    required init?(coder: NSCoder) { nil }

    var neededHeight: CGFloat { 11 + 17 + 3 + summaryHeight + 8 + 15 + 12 }

    override func draw(_ dirtyRect: NSRect) {
        let theme = FanitoSettingsTheme.self
        let inset = selected ? 0.75 : 0.25
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: 10, yRadius: 10)
        theme.surface.setFill()
        shape.fill()
        (selected ? theme.accent : theme.border).setStroke()
        shape.lineWidth = selected ? 1.5 : 0.5
        shape.stroke()

        let radio = NSRect(x: bounds.width - 14 - 16, y: 12, width: 16, height: 16)
        if selected {
            theme.accent.setFill()
            NSBezierPath(ovalIn: radio).fill()
            NSColor.white.setFill()
            NSBezierPath(ovalIn: radio.insetBy(dx: 5, dy: 5)).fill()
        } else {
            theme.primaryText.opacity(0.3).setStroke()
            NSBezierPath(ovalIn: radio.insetBy(dx: 0.5, dy: 0.5)).stroke()
        }
        let width = bounds.width - 28
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]
        name.draw(with: NSRect(x: 14, y: 11, width: width - 22, height: 17), options: options)
        summary.draw(with: NSRect(x: 14, y: 31, width: width, height: summaryHeight), options: options)
        schedule.draw(with: NSRect(x: 14, y: bounds.height - 12 - 15, width: width, height: 15), options: options)
    }
}
