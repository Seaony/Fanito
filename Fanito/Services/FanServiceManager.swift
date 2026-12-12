import AppKit
import Foundation
import ServiceManagement

/// 后台服务在系统里的注册状态。
enum FanServiceRegistration: Equatable {
    case enabled
    case requiresApproval
    case notRegistered
    case unavailable
}

/// `FanController` 用到的服务注册能力；单独成协议是为了不碰真实系统服务也能测试控制流程。
@MainActor
protocol FanServiceControlling: AnyObject {
    @discardableResult func refresh() -> FanServiceRegistration
    func register() throws
    func openSettings()
    func needsReRegistration(runningBuild: String?) -> Bool
    func markCurrentBundleRegistered()
    func reRegister() async throws
}

/// 用 SMAppService 注册 / 注销随 App 打包的特权后台服务。
@MainActor
final class FanServiceManager: FanServiceControlling {
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private var service: SMAppService {
        SMAppService.daemon(plistName: FanitoService.helperPlistName)
    }

    private(set) var registration: FanServiceRegistration = .notRegistered

    /// 重新读取系统里的注册状态。
    @discardableResult
    func refresh() -> FanServiceRegistration {
        switch service.status {
        case .enabled: registration = .enabled
        case .requiresApproval: registration = .requiresApproval
        case .notRegistered, .notFound: registration = .notRegistered
        @unknown default: registration = .unavailable
        }
        return registration
    }

    func register() throws {
        defer { refresh() }
        try service.register()
    }

    func unregister() async throws {
        defer { refresh() }
        try await service.unregister()
    }

    /// 打开系统设置里的「登录项」页。
    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    // MARK: 更新后重新注册

    private static let registeredPathKey = "fan.service.registeredPath"
    private static let registeredBuildKey = "fan.service.registeredBuild"

    /// 当前 App 的构建号。
    static var currentBuild: String {
        HelperLaunchBuild.sanitized(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
    }

    /// App 被覆盖更新或换了位置后，旧版服务进程还在跑，要重新注册一次才会换成新版。
    /// `runningBuild` 是服务自己报的构建号。
    func needsReRegistration(runningBuild: String?) -> Bool {
        // 服务读不到构建号时报 "unknown"，没有可比的信息，不据此重装
        if let runningBuild, runningBuild != "unknown", runningBuild != Self.currentBuild { return true }
        guard let savedPath = defaults.string(forKey: Self.registeredPathKey) else { return false }
        if savedPath != Bundle.main.bundlePath { return true }
        // 只有连接中断、拿不到回复时才查注册记录。旧版只存路径，也要能恢复一次。
        return runningBuild == nil && defaults.string(forKey: Self.registeredBuildKey) != Self.currentBuild
    }

    /// 记下当前这份 App 已经对应了正在跑的服务。
    func markCurrentBundleRegistered() {
        defaults.set(Bundle.main.bundlePath, forKey: Self.registeredPathKey)
        defaults.set(Self.currentBuild, forKey: Self.registeredBuildKey)
    }

    /// 注销再注册。launchd 要稍等片刻才会清掉旧的提交，之后才能用同一个标签重新注册。
    func reRegister() async throws {
        try await unregister()
        for attempt in 0..<3 {
            do {
                try register()
                markCurrentBundleRegistered()
                return
            } catch {
                guard attempt < 2 else { throw error }
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }
}
