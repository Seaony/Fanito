import Foundation
import IOKit

/// 某一刻占用最高的应用，随温度历史存盘
nonisolated struct BusyApp: Codable, Equatable, Sendable {
    let name: String
    /// 已知系统进程的名字是英文 key，显示前要本地化
    var isLocalizedName = false
    /// 取图标用的应用路径，命令行工具和没有应用包的进程为 nil
    var iconPath: String?
    let percent: Double

    var title: String { isLocalizedName ? FanitoLocalization.string(name) : name }
}

nonisolated struct BusyApps: Equatable, Sendable {
    var cpu: BusyApp?
    var gpu: BusyApp?
    /// 读数是什么时候的（系统启动后的秒数）。满载时 ps 要等好几秒，不能按返回的时刻算
    var capturedAt: TimeInterval = 0
}

/// 找出 CPU 和 GPU 各自占用最高的应用。面板关着也要跑，温度曲线回看时才知道当时是谁在忙。
actor BusyAppReader {
    static let interval: TimeInterval = 10
    private var previous: (times: [Int32: UInt64], uptime: TimeInterval)?

    func read() async -> BusyApps? {
        let last = previous
        let (times, uptime, apps) = await Task.detached(priority: .utility) {
            var times: [Int32: UInt64] = [:], gpu: [Int32: Double] = [:]
            var uptime = ProcessInfo.processInfo.systemUptime
            let samples = ProcessCPU.readBusySamples {
                times = Self.gpuTimes()
                uptime = ProcessInfo.processInfo.systemUptime
                gpu = last.map { Self.gpuPercents(from: $0.times, to: times, seconds: uptime - $0.uptime) } ?? [:]
                return Set(gpu.keys)
            }
            var apps = samples.map { Self.busiest($0, gpu: gpu, cores: ProcessInfo.processInfo.activeProcessorCount) }
            apps?.capturedAt = uptime
            return (times, uptime, apps)
        }.value
        previous = (times, uptime)
        return apps
    }

    nonisolated static func busiest(_ samples: [ProcessCPU.Sample], gpu: [Int32: Double], cores: Int) -> BusyApps {
        func app(_ usage: AppCPUUsage?) -> BusyApp? {
            guard let usage, usage.percent > 0 else { return nil }
            return BusyApp(name: usage.name, isLocalizedName: usage.isLocalizedName,
                           iconPath: usage.bundlePath ?? usage.iconPath, percent: min(100, usage.percent))
        }
        // GPU 按同样的归组规则合并，网页和 Electron 的 GPU 进程才会算到主程序头上
        let graphics = samples.compactMap { sample in
            gpu[sample.pid].map { ProcessCPU.Sample(pid: sample.pid, percent: $0, path: sample.path) }
        }
        return BusyApps(cpu: app(ProcessCPU.group(samples, cores: cores).groups.first),
                        gpu: app(ProcessCPU.group(graphics, cores: 1).groups.first))
    }

    /// 两次累计用时之差换算成占用率。隔得太久（中途停过采样）算出来的是整段平均，不是现在的占用，也不算。进程号被复用或图形上下文关掉后累计值会变小，这一轮不算。
    nonisolated static func gpuPercents(from old: [Int32: UInt64], to new: [Int32: UInt64], seconds: TimeInterval) -> [Int32: Double] {
        guard seconds > 0, seconds <= interval * 3 else { return [:] }
        return new.reduce(into: [:]) { result, item in
            guard let before = old[item.key], item.value > before else { return }
            result[item.key] = Double(item.value - before) / 1e9 / seconds * 100
        }
    }

    /// 每个进程累计用掉的 GPU 时间（纳秒），普通权限就能读。Intel 机型没有这项，返回空。
    nonisolated private static func gpuTimes() -> [Int32: UInt64] {
        var times: [Int32: UInt64] = [:]
        var accelerators: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS
        else { return times }
        defer { IOObjectRelease(accelerators) }
        while case let accelerator = IOIteratorNext(accelerators), accelerator != 0 {
            defer { IOObjectRelease(accelerator) }
            var clients: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &clients) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(clients) }
            while case let client = IOIteratorNext(clients), client != 0 {
                defer { IOObjectRelease(client) }
                func property(_ key: String) -> Any? {
                    IORegistryEntryCreateCFProperty(client, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                }
                // 形如「pid 171, WindowServer」
                guard let creator = property("IOUserClientCreator") as? String, creator.hasPrefix("pid "),
                      let pid = Int32(creator.dropFirst(4).prefix { $0.isNumber }),
                      let usage = property("AppUsage") as? [[String: Any]] else { continue }
                times[pid, default: 0] += usage.reduce(0) {
                    $0 + (($1["accumulatedGPUTime"] as? NSNumber)?.uint64Value ?? 0)
                }
            }
        }
        return times
    }
}
