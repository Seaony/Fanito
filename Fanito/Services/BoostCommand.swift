import AppIntents
import AppKit

/// 冲刺的两个外部入口：终端里的 `Fanito --boost 10` / `--boost off`，和「快捷指令」里的动作。
/// 命令行进程不碰风扇，只把请求发给正在运行的 Fanito，再打印它的答复。
enum BoostCommand {
    enum Request: Equatable {
        case start(minutes: Int)
        case end

        init?(argument: String?) {
            if argument == "off" { self = .end; return }
            guard let minutes = argument.flatMap(Int.init), FanController.boostMinutes.contains(minutes) else { return nil }
            self = .start(minutes: minutes)
        }

        var argument: String {
            switch self {
            case .start(let minutes): String(minutes)
            case .end: "off"
            }
        }
    }

    private static let requestNotification = Notification.Name("com.seaony.Fanito.boost")
    private static let replyNotification = Notification.Name("com.seaony.Fanito.boostReply")

    /// 执行请求，返回失败原因；成功为 nil。开始冲刺要等风扇确认生效才算成功，终端里才能放心接 `&&`。
    static func perform(_ request: Request, on controller: FanController) async -> String? {
        switch request {
        case .start(let minutes):
            do {
                try controller.startBoost(minutes: minutes)
                try await controller.waitUntilBoostTakesEffect()
            } catch {
                return (error as? FanController.BoostProblem)?.message ?? error.localizedDescription
            }
        case .end:
            controller.endBoost()
        }
        return nil
    }

    /// 正在运行的 Fanito 用：接收命令行发来的请求。
    static func listen(for controller: FanController) {
        DistributedNotificationCenter.default().addObserver(
            forName: requestNotification, object: nil, queue: .main
        ) { [weak controller] notification in
            let info = notification.userInfo as? [String: String]
            MainActor.assumeIsolated {
                guard let controller, let id = info?["id"], let request = Request(argument: info?["request"]) else { return }
                Task {
                    var reply = ["id": id]
                    reply["problem"] = await perform(request, on: controller)
                    DistributedNotificationCenter.default().postNotificationName(
                        replyNotification, object: nil, userInfo: reply, deliverImmediately: true
                    )
                }
            }
        }
    }

    /// 命令行进程用：发出请求，等答复，打印结果后退出。
    static func runFromCommandLine(argument: String?) -> Never {
        func fail(_ message: String) -> Never {
            FileHandle.standardError.write(Data((message + "\n").utf8))
            exit(EXIT_FAILURE)
        }
        guard let request = Request(argument: argument) else {
            let range = FanController.boostMinutes
            fail("Usage: Fanito --boost <minutes, \(range.lowerBound)-\(range.upperBound)> | --boost off")
        }
        let running = Bundle.main.bundleIdentifier.map(NSRunningApplication.runningApplications(withBundleIdentifier:)) ?? []
        guard running.contains(where: { !$0.isTerminated && $0.processIdentifier != getpid() }) else {
            fail("Fanito isn't running. Open it first.")
        }
        let id = UUID().uuidString
        var reply: [String: String]?
        let center = DistributedNotificationCenter.default()
        center.addObserver(forName: replyNotification, object: nil, queue: .main) { notification in
            let info = notification.userInfo as? [String: String]
            MainActor.assumeIsolated { if info?["id"] == id { reply = info } }
        }
        center.postNotificationName(
            requestNotification, object: nil, userInfo: ["id": id, "request": request.argument], deliverImmediately: true
        )
        let deadline = Date(timeIntervalSinceNow: FanController.boostStartTimeout + 5)
        while reply == nil, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        guard let reply else { fail("Fanito didn't respond. Quit it and open it again.") }
        if let problem = reply["problem"] { fail(problem) }
        switch request {
        case .start(let minutes): print("Boosting for \(minutes) min.")
        case .end: print("Boost ended.")
        }
        exit(EXIT_SUCCESS)
    }
}

/// 快捷指令里显示的失败原因。
nonisolated struct BoostIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { "\(message)" }
}

struct StartBoostIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Boost"
    static let description = IntentDescription("Runs Strong Cooling for a while, then goes back to the mode you were using.")
    static var parameterSummary: some ParameterSummary { Summary("Boost for \(\.$minutes) min") }

    @Parameter(title: "Minutes", default: 10, inclusiveRange: (1, 1440))
    var minutes: Int

    @MainActor
    func perform() async throws -> some IntentResult {
        try await FanitoAppDelegate.boost(.start(minutes: minutes))
        return .result()
    }
}

struct EndBoostIntent: AppIntent {
    static let title: LocalizedStringResource = "End Boost"
    static let description = IntentDescription("Goes back to the mode you were using before the boost.")

    @MainActor
    func perform() async throws -> some IntentResult {
        try await FanitoAppDelegate.boost(.end)
        return .result()
    }
}
