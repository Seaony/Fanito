import AppKit
import SwiftUI

@MainActor
final class FanitoAppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: FanitoAppDelegate?
    weak var panelWindow: NSWindow?
    private weak var settingsWindow: NSWindow?
    private weak var monitor: SystemMonitor?
    private weak var fanController: FanController?
    private var showSettings: (() -> Void)?
    private var defaultsObserver: NSObjectProtocol?
    private var mouseMovedMonitor: Any?
    private var isOpeningSettings = false

    override init() {
        super.init()
        Self.shared = self
    }

    func configure(monitor: SystemMonitor, fanController: FanController, opener: @escaping () -> Void) {
        self.monitor = monitor
        self.fanController = fanController
        monitor.connect(fanController)
        showSettings = opener
    }

    /// 退出前先把风扇交还 macOS；交还要等服务回复，所以先回 terminateLater，结果出来再答复。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let fanController else { return .terminateNow }
        // 注销、关机、重启发来的退出带原因（kAEQuitAll / kAEShutDown / kAERestart / kAEReallyLogOut），这时不弹提示。
        // 头文件把它定义成参数，常见写法按属性读，两处都看
        let quitEvent = NSAppleEventManager.shared().currentAppleEvent
        let isSystemShutdown = quitEvent?.paramDescriptor(forKeyword: kAEQuitReason) != nil
            || quitEvent?.attributeDescriptor(forKeyword: kAEQuitReason) != nil
        var immediate: Bool?
        var isWaiting = false
        fanController.handBackBeforeQuit(isSystemShutdown: isSystemShutdown) { shouldQuit in
            if isWaiting {
                sender.reply(toApplicationShouldTerminate: shouldQuit)
            } else {
                immediate = shouldQuit
            }
        }
        if let immediate { return immediate ? .terminateNow : .terminateCancel }
        isWaiting = true
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyPreferences()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPreferences() }
        }
        installMouseMovedRouting()
    }

    /// 鼠标在面板、设置窗口上移动时直接交给这个窗口，不走系统的广播。
    /// 系统会把移动事件也发给「在后台收鼠标移动」的窗口，菜单栏图标的副本窗口会卡在这个状态，
    /// 每次移动都把光标设回箭头，和悬停设的小手来回抢，光标就闪。
    private func installMouseMovedRouting() {
        mouseMovedMonitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let window = event.window, window.isVisible,
                      window === self.panelWindow || window === self.settingsWindow else { return false }
                window.sendEvent(event)
                return true
            }
            return handled ? nil : event
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
        if let mouseMovedMonitor { NSEvent.removeMonitor(mouseMovedMonitor) }
        NotificationCenter.default.removeObserver(self)
    }

    func registerSettingsWindow(_ window: NSWindow) {
        guard settingsWindow !== window else { return }
        if let settingsWindow {
            NotificationCenter.default.removeObserver(self, name: nil, object: settingsWindow)
        }
        settingsWindow = window
        focusSettingsIfReady()
        window.titlebarSeparatorStyle = .none
        window.initialFirstResponder = nil
        window.title = FanitoLocalization.string("Settings")
        NotificationCenter.default.addObserver(
            self, selector: #selector(settingsWillClose), name: NSWindow.willCloseNotification, object: window
        )
        // 和面板一样：是当前窗口或没被完全挡住才算开着；隐藏、最小化、被挡住时回到慢采样
        for name in [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
        ] {
            NotificationCenter.default.addObserver(
                self, selector: #selector(settingsVisibilityChanged), name: name, object: window
            )
        }
    }

    func openSettings() {
        // 先标记设置开着，面板收起时界面数据不中断
        monitor?.setSettingsOpen(true)
        panelWindow?.orderOut(nil)
        isOpeningSettings = true
        NSApp.setActivationPolicy(.regular)
        showSettings?()
        // 用户主动打开设置时，不依赖前台应用让出激活权。
        NSApp.activate(ignoringOtherApps: true)
        focusSettingsIfReady()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        focusSettingsIfReady()
    }

    private func focusSettingsIfReady() {
        guard isOpeningSettings, NSApp.isActive, let settingsWindow else { return }
        settingsWindow.makeKeyAndOrderFront(nil)
        settingsWindow.makeMain()
        isOpeningSettings = false
    }

    @objc private func settingsVisibilityChanged(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        monitor?.setSettingsOpen(window.isKeyWindow || window.occlusionState.contains(.visible))
    }

    @objc private func settingsWillClose() {
        monitor?.setSettingsOpen(false)
        isOpeningSettings = false
        restoreActivationPolicy(settingsVisible: false)
    }

    private func restoreActivationPolicy(settingsVisible: Bool) {
        let showDock = UserDefaults.standard.bool(forKey: PreferenceKey.showDockIcon)
        NSApp.setActivationPolicy(showDock || settingsVisible || isOpeningSettings ? .regular : .accessory)
    }

    private func applyPreferences() {
        let defaults = UserDefaults.standard
        switch AppAppearance(rawValue: defaults.string(forKey: PreferenceKey.appearance) ?? "system") ?? .system {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        let interval = defaults.object(forKey: PreferenceKey.samplingInterval) as? Double ?? 0.5
        monitor?.setSamplingInterval(interval)
        settingsWindow?.title = FanitoLocalization.string("Settings")
        restoreActivationPolicy(settingsVisible: settingsWindow?.isVisible == true)
    }
}

// 窗口由系统 Settings 场景创建，这里只登记激活和关闭行为。
struct SettingsWindowRegistration: NSViewRepresentable {
    let appDelegate: FanitoAppDelegate

    func makeNSView(context: Context) -> RegistrationView {
        RegistrationView(appDelegate: appDelegate)
    }

    func updateNSView(_ nsView: RegistrationView, context: Context) {
        nsView.window?.title = FanitoLocalization.string("Settings")
    }

    final class RegistrationView: NSView {
        let appDelegate: FanitoAppDelegate

        init(appDelegate: FanitoAppDelegate) {
            self.appDelegate = appDelegate
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            appDelegate.registerSettingsWindow(window)
        }
    }
}
