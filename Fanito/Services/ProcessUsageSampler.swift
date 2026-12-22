import AppKit

/// 合并到同一个应用（或同一类系统进程）下的 CPU 占用
nonisolated struct AppCPUUsage: Equatable, Sendable {
    nonisolated enum Kind: Equatable, Sendable {
        /// 装在 .app 里的普通应用，运行中且是常规应用时可以退出
        case app
        /// 系统自带的进程或系统界面组件，不给退出
        case system
        /// 命令行工具等其他进程
        case other
    }

    let id: String
    let name: String
    /// 已知系统进程的名字和说明是英文 key，显示前要本地化
    let isLocalizedName: Bool
    let kind: Kind
    let bundlePath: String?
    let iconPath: String?
    let symbol: String?
    let note: String?
    var processCount: Int
    /// 占整机 CPU 的比例（0–100），和 CPU 区块同一口径
    var percent: Double
    /// 每个核心 100% 的口径，和活动监视器一致
    var perCorePercent: Double
}

nonisolated struct ProcessCPUSnapshot: Equatable, Sendable {
    var groups: [AppCPUUsage]
    var processCount: Int
    /// 程序坞里有图标的应用数，菜单栏小工具和后台进程不算
    var appCount = 0
    /// 这些应用的路径，用来判断哪一行能退出
    var runningAppPaths: Set<String> = []
}

nonisolated enum ProcessCPU {
    nonisolated struct Sample: Equatable, Sendable {
        let pid: Int32
        /// ps 的 %cpu：每个核心 100%
        let percent: Double
        let path: String
    }

    nonisolated struct Identity: Equatable, Sendable {
        let id: String
        let name: String
        var isLocalizedName = false
        let kind: AppCPUUsage.Kind
        var bundlePath: String?
        var iconPath: String?
        var symbol: String?
        var note: String?
    }

    /// ps 是 setuid root，能读到 WindowServer、Spotlight 这类 root 进程；App 自己直接读会漏掉这些常见发热源。
    static func readSamples() -> [Sample]? {
        guard let (output, pid) = run(["-axww", "-o", "pid=,pcpu=,comm="]) else { return nil }
        return parse(output, excluding: pid)
    }

    /// 只要在忙的进程。查全部进程的路径占了 ps 一大半开销，先列占用率，再给有占用的和 `also` 里的查路径。
    /// `also` 在两步之间调用，GPU 用时跟占用率才是同一刻的。
    static func readBusySamples(also requested: () -> Set<Int32>) -> [Sample]? {
        guard let (list, own) = run(["-axo", "pid=,pcpu="]) else { return nil }
        let pids = requested()
        let busy = list.split(separator: "\n").compactMap { line -> Int32? in
            let fields = line.split(separator: " ")
            guard fields.count == 2, let pid = Int32(fields[0]), pid != own, let percent = Double(fields[1]),
                  percent > 0 || pids.contains(pid) else { return nil }
            return pid
        }
        guard !busy.isEmpty else { return [] }
        return run(["-ww", "-o", "pid=,pcpu=,comm=", "-p", busy.map(String.init).joined(separator: ",")])
            .map { parse($0.output) }
    }

    private static func run(_ arguments: [String]) -> (output: String, pid: Int32)? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = arguments
        // 有些语言环境用逗号做小数点，Double 解析不了。
        process.environment = ["LC_ALL": "C"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        // 按进程号查时，两步之间有进程退出也会返回 1，读到内容就算成功
        guard process.terminationStatus == 0 || !data.isEmpty else { return nil }
        return (String(decoding: data, as: UTF8.self), process.processIdentifier)
    }

    static func read() -> ProcessCPUSnapshot? {
        guard let samples = readSamples() else { return nil }
        var snapshot = group(samples, cores: ProcessInfo.processInfo.activeProcessorCount)
        // 现查运行中应用一次要 10 毫秒左右，放在主线程上每次刷新都会卡一下，跟 ps 一起在后台查
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        snapshot.appCount = apps.count
        snapshot.runningAppPaths = Set(apps.compactMap { $0.bundleURL?.standardizedFileURL.path })
        return snapshot
    }

    static func parse(_ output: String, excluding excluded: Int32? = nil) -> [Sample] {
        output.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard fields.count == 3, let pid = Int32(fields[0]), pid != excluded,
                  let percent = Double(fields[1]), percent.isFinite else { return nil }
            let path = fields[2].drop { $0 == " " }
            guard !path.isEmpty else { return nil }
            return Sample(pid: pid, percent: max(0, percent), path: String(path))
        }
    }

    static func group(_ samples: [Sample], cores: Int) -> ProcessCPUSnapshot {
        let cores = Double(max(1, cores))
        var groups: [String: AppCPUUsage] = [:]
        for sample in samples {
            let identity = identity(forPath: sample.path)
            var usage = groups[identity.id] ?? AppCPUUsage(
                id: identity.id, name: identity.name, isLocalizedName: identity.isLocalizedName, kind: identity.kind,
                bundlePath: identity.bundlePath, iconPath: identity.iconPath, symbol: identity.symbol,
                note: identity.note, processCount: 0, percent: 0, perCorePercent: 0
            )
            usage.processCount += 1
            usage.perCorePercent += sample.percent
            usage.percent = usage.perCorePercent / cores
            groups[identity.id] = usage
        }
        let sorted = groups.values.sorted {
            $0.perCorePercent != $1.perCorePercent ? $0.perCorePercent > $1.perCorePercent : $0.id < $1.id
        }
        return ProcessCPUSnapshot(groups: sorted, processCount: samples.count)
    }

    static func identity(forPath path: String) -> Identity {
        // ps 读不到参数的进程只给括号里的名字，比如「(xcodebuild)」，没有路径可判断，按命令行工具处理。
        if path.count > 2, path.hasPrefix("("), path.hasSuffix(")") {
            let name = String(path.dropFirst().dropLast())
            return knownGroups[name] ?? Identity(id: path, name: name, kind: .other)
        }
        let executable = (path as NSString).lastPathComponent
        if let known = knownGroups[executable] { return known }
        if executable.hasPrefix("com.apple.WebKit.") { return webContent }
        // 取最外层的 .app：Chrome、Electron 的 Helper 本身也是 .app，套在主程序里面。
        if let range = path.range(of: ".app/") {
            let bundle = String(path[..<range.lowerBound]) + ".app"
            let name = ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
            return Identity(id: bundle, name: name, kind: bundle.hasPrefix("/System/Library/") ? .system : .app,
                            bundlePath: bundle)
        }
        let system = !path.hasPrefix("/") || systemPrefixes.contains { path.hasPrefix($0) }
        return Identity(id: path, name: executable, kind: system ? .system : .other)
    }

    private static let systemPrefixes = ["/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/bin/", "/Library/Apple/"]

    private static let webContent = Identity(
        id: "webkit", name: "Web content", isLocalizedName: true, kind: .other, symbol: "globe",
        note: "Web pages shown by Safari and other apps that use WebKit."
    )

    private static let knownGroups: [String: Identity] = {
        let spotlight = Identity(
            id: "spotlight", name: "Spotlight indexing", isLocalizedName: true, kind: .system,
            iconPath: "/System/Library/CoreServices/Spotlight.app",
            note: "Spotlight is indexing your disks. It calms down once indexing finishes."
        )
        let timeMachine = Identity(
            id: "time-machine", name: "Time Machine", isLocalizedName: true, kind: .system,
            iconPath: "/System/Applications/Time Machine.app",
            note: "Time Machine is backing up. It calms down once the backup finishes."
        )
        let photos = Identity(
            id: "photo-analysis", name: "Photo analysis", isLocalizedName: true, kind: .system,
            iconPath: "/System/Applications/Photos.app",
            note: "Photos is analyzing your library. It usually runs while the Mac is idle and stops when it's done."
        )
        let windowServer = Identity(
            id: "window-server", name: "WindowServer", kind: .system, symbol: "display",
            note: "Draws everything on screen. High-refresh external displays and heavy animation push it up."
        )
        return [
            "mds": spotlight, "mds_stores": spotlight, "mdworker": spotlight, "mdworker_shared": spotlight,
            "mdsync": spotlight, "mdbulkimport": spotlight, "corespotlightd": spotlight, "managedcorespotlightd": spotlight,
            "backupd": timeMachine, "backupd-helper": timeMachine,
            "photoanalysisd": photos, "mediaanalysisd": photos,
            "WindowServer": windowServer,
        ]
    }()
}

/// 只在面板打开时每 2 秒跑一次 ps，关面板就停
final class ProcessUsageSampler {
    private var task: Task<Void, Never>?
    private let read: @Sendable () -> ProcessCPUSnapshot?
    var onUpdate: ((ProcessCPUSnapshot) -> Void)?

    init(read: @escaping @Sendable () -> ProcessCPUSnapshot? = { ProcessCPU.read() }) {
        self.read = read
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self, read] in
            while !Task.isCancelled {
                let snapshot = await Task.detached(priority: .utility) { read() }.value
                guard !Task.isCancelled else { return }
                if let snapshot { self?.onUpdate?(snapshot) }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }
}
