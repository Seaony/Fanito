import Darwin
import Foundation

@main
enum FanitoHelperMain {
    static func main() {
        let service = FanitoHelperService()

        // launchd 在升级和关机时发 SIGTERM，先交还系统策略再退出。
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM)
        let interrupt = DispatchSource.makeSignalSource(signal: SIGINT)
        for source in [term, interrupt] {
            // 显式 @Sendable 让闭包保持 nonisolated，
            // 否则 libdispatch 在全局并发队列上跑它时会触发 executor 断言而崩溃，跳过交还。
            source.setEventHandler { @Sendable in
                service.restoreForShutdown()
                exit(EXIT_SUCCESS)
            }
            source.resume()
        }
        let power = SystemPowerObserver(name: FanitoService.helperBundleID) { event in
            switch event {
            case .willSleep:
                service.prepareForSleep()
            case .didWake:
                service.systemDidWake()
            }
        }
        power.start()
        withExtendedLifetime(power) {
            service.run()
        }
    }
}
