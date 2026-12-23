import Darwin
import Foundation

enum FanitoSystemInfo {
    nonisolated static var versionNumber: String {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let base = "\(version.majorVersion).\(version.minorVersion)"
        return version.patchVersion == 0 ? base : "\(base).\(version.patchVersion)"
    }

    nonisolated static let buildNumber: String = {
        var size = 0
        guard sysctlbyname("kern.osversion", nil, &size, nil, 0) == 0 else { return "—" }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.osversion", &bytes, &size, nil, 0) == 0 else { return "—" }
        return String(cString: bytes)
    }()

    /// 距上次开机多久，含睡眠；`systemUptime` 睡眠时不走，合盖用的笔记本会少很多
    nonisolated static var timeSinceBoot: TimeInterval {
        TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
    }

    nonisolated static func versionDescription(language: AppLanguage = FanitoLocalization.currentLanguage) -> String {
        String(
            format: FanitoLocalization.string("macOS %@ (%@)", language: language),
            locale: language.locale,
            versionNumber, buildNumber
        )
    }
}
