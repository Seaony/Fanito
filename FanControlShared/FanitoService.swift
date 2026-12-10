import Foundation

/// App 与特权后台服务共用的标识。
nonisolated enum FanitoService {
    static let helperBundleID = "com.seaony.Fanito.helper"
    static let helperPlistName = "\(helperBundleID).plist"
    static let appBundleID = "com.seaony.Fanito"
}

/// 后台服务写风扇的最坏耗时，两边共用，App 的回复超时不会短于服务自己的解锁重试。
nonisolated enum FanControlTiming {
    static let maximumFanCount = 8
    static let manualModeUnlockSettle: TimeInterval = 0.5
    static let manualModeUnlockDeadline: TimeInterval = 30
    /// 每个风扇解锁前后的 SMC 读写余量。
    static let perFanIOAllowance: TimeInterval = 1

    /// 风扇是依次解锁的，所以每个风扇都可能用满一次解锁时间。
    static func writeReplyTimeout(fanCount: Int, base: TimeInterval) -> TimeInterval {
        let fans = min(max(fanCount, 1), maximumFanCount)
        let perFan = manualModeUnlockSettle + manualModeUnlockDeadline + perFanIOAllowance
        return base + Double(fans) * perFan
    }
}

/// 服务进程启动时所属 App 的构建号。
nonisolated enum HelperLaunchBuild {
    /// 服务位于 Fanito.app/Contents/Library/LaunchServices/，自己没有 Info.plist，
    /// 所以读外层 App 的 CFBundleVersion。进程启动时读一次，之后读到的可能是被替换后的包。
    static func read(executableURL: URL) -> String {
        let contents = executableURL.resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard contents.lastPathComponent == "Contents",
              let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let build = info["CFBundleVersion"] as? String else { return "unknown" }
        return sanitized(build)
    }

    /// 只允许短版本号离开服务进程。
    static func sanitized(_ build: String) -> String {
        build.range(of: #"^[A-Za-z0-9._+-]{1,40}$"#, options: .regularExpression) == nil ? "unknown" : build
    }
}
