import Combine
import Foundation
import os

/// 记录方式：多久记一行、留多少天
nonisolated enum HistoryLogMode: String, CaseIterable, Sendable {
    case daily, detailed, longTerm

    var interval: TimeInterval {
        switch self {
        case .daily: 10
        case .detailed: 2
        case .longTerm: 60
        }
    }

    var days: Int {
        switch self {
        case .daily: 30
        case .detailed: 7
        case .longTerm: 90
        }
    }

    /// 按实测每行约 90 字节、电脑一直开着估算
    var estimatedBytes: Int64 { Int64(86_400 / interval) * Int64(days) * 90 }

    static func read(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: PreferenceKey.historyLogMode).flatMap(Self.init(rawValue:)) ?? .daily
    }
}

nonisolated struct HistoryLogEntry: Sendable {
    let date: Date
    var cpu, gpu, ssd, battery: Double?
    /// 按风扇序号排好，这次没读到的为 nil
    var fans: [Double?]
    var mode: String
    var watts, cpuLoad, gpuLoad: Double?
    var busy = BusyApps()

    var isEmpty: Bool {
        [cpu, gpu, ssd, battery, watts, cpuLoad, gpuLoad].allSatisfy { $0 == nil } && fans.allSatisfy { $0 == nil }
    }
}

/// 历史记录：每天一个 CSV，默认关闭。只清理自己命名的过期文件，关掉记录不删已有的。
@MainActor
final class HistoryLog: ObservableObject {
    struct Stats: Equatable {
        var days = 0
        var bytes: Int64 = 0
        var latest: URL?
    }

    @Published private(set) var stats = Stats()
    /// 最近一次没写进去的原因，写成功后清掉
    @Published private(set) var failure: String?

    let directory: URL
    private(set) var mode: HistoryLogMode?
    private var lastRecorded: TimeInterval?
    private var lastDay: String?
    private var fanCount = 0

    private nonisolated static let queue = DispatchQueue(label: "\(FanitoService.appBundleID).history-log", qos: .utility)
    private nonisolated static let log = Logger(subsystem: FanitoService.appBundleID, category: "history-log")

    init(directory: URL) {
        self.directory = directory
    }

    /// nil 为关闭
    func setMode(_ next: HistoryLogMode?) {
        guard next != mode else { return }
        mode = next
        lastRecorded = nil
        lastDay = nil
        failure = nil
        refreshStats()
    }

    func isDue(at uptime: TimeInterval) -> Bool {
        guard let mode else { return false }
        // 采样时刻有零点几秒的抖动，差一点点也算到点，不然会隔一次才记
        return lastRecorded.map { uptime - $0 >= mode.interval - 0.25 } ?? true
    }

    func record(_ entry: HistoryLogEntry, at uptime: TimeInterval) {
        guard let mode, isDue(at: uptime), !entry.isEmpty else { return }
        lastRecorded = uptime
        // 列数以见过的最多风扇数为准，某次少读一台时留空，不让后面的列错位
        fanCount = max(fanCount, entry.fans.count)
        let day = Self.day(entry.date)
        let newDay = day != lastDay
        lastDay = day
        let directory = directory, count = fanCount
        let header = Self.header(fanCount: count), row = Self.row(entry, fanCount: count)
        Self.queue.async { [weak self] in
            var problem: String?
            do {
                try Self.append(row, header: header, to: directory.appendingPathComponent(Self.fileName(day)))
                if newDay { try Self.removeExpired(in: directory, keeping: mode.days, today: entry.date) }
            } catch {
                problem = error.localizedDescription
                Self.log.error("History log not written: \(error.localizedDescription, privacy: .private)")
            }
            let stats = Self.stats(in: directory)
            Task { @MainActor [weak self, problem] in self?.finish(stats, failure: problem) }
        }
    }

    func refreshStats() {
        let directory = directory
        Self.queue.async { [weak self] in
            let stats = Self.stats(in: directory)
            Task { @MainActor [weak self] in
                guard let self else { return }
                finish(stats, failure: failure)
            }
        }
    }

    /// 等已经排队的行写完，退出前用
    func flush() { Self.queue.sync {} }

    /// 目录这次没读出来就保留上一次的统计
    private func finish(_ stats: Stats?, failure: String?) {
        if let stats, self.stats != stats { self.stats = stats }
        if self.failure != failure { self.failure = failure }
    }

    /// 换成这种方式会不会删掉已有的文件，设置页据此决定要不要先问一声。目录读不出来就当会删
    func mayDelete(under mode: HistoryLogMode, today: Date = Date()) -> Bool {
        do { return try !Self.expired(in: directory, keeping: mode.days, today: today).isEmpty } catch { return true }
    }

    // MARK: 文件

    nonisolated static func fileName(_ day: String) -> String { "Fanito \(day).csv" }

    nonisolated static func day(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// 文件名固定用公历，系统设成佛历、和历时也能按天排序和清理
    private nonisolated static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    /// 只认自己的文件名，用户放进来的其他文件不算也不删
    private nonisolated static func files(in directory: URL) throws -> [(day: String, url: URL)] {
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
            // 还没记过
            return []
        }
        return urls.compactMap { url -> (day: String, url: URL)? in
            guard let match = url.lastPathComponent.wholeMatch(of: /Fanito (\d{4}-\d{2}-\d{2})\.csv/) else { return nil }
            return (String(match.1), url)
        }.sorted { $0.day < $1.day }
    }

    private nonisolated static func expired(in directory: URL, keeping days: Int, today: Date) throws -> [URL] {
        guard let first = calendar.date(byAdding: .day, value: 1 - days, to: today) else { return [] }
        let oldest = day(first)
        return try files(in: directory).filter { $0.day < oldest }.map(\.url)
    }

    private nonisolated static func removeExpired(in directory: URL, keeping days: Int, today: Date) throws {
        for url in try expired(in: directory, keeping: days, today: today) { try FileManager.default.removeItem(at: url) }
    }

    private nonisolated static func stats(in directory: URL) -> Stats? {
        guard let files = try? files(in: directory) else { return nil }
        let bytes = files.reduce(Int64(0)) {
            $0 + Int64((try? FileManager.default.attributesOfItem(atPath: $1.url.path)[.size] as? Int) ?? 0)
        }
        return Stats(days: files.count, bytes: bytes, latest: files.last?.url)
    }

    private nonisolated static func append(_ row: String, header: String, to url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            // 带 BOM，表格软件才会按 UTF-8 打开，中文不乱码
            // 查不到文件不等于没有，禁止覆盖才不会冲掉当天已有的记录
            try Data(("\u{FEFF}" + header + "\n" + row + "\n").utf8).write(to: url, options: .withoutOverwriting)
            return
        }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        let end = try file.seekToEnd()
        var data = Data((row + "\n").utf8)
        // 上次写到一半就断电时，最后一行没有换行，另起一行再写
        if end > 0 {
            try file.seek(toOffset: end - 1)
            if try file.read(upToCount: 1) != Data("\n".utf8) { data.insert(UInt8(ascii: "\n"), at: 0) }
        }
        try file.seekToEnd()
        try file.write(contentsOf: data)
    }

    // MARK: 内容

    /// 温度固定用摄氏度：同一个文件里中途换单位会没法比较
    nonisolated static func header(fanCount: Int) -> String {
        func text(_ key: String) -> String { FanitoLocalization.string(key) }
        let fans = (0..<fanCount).map { index in
            (fanCount == 2 ? text(index == 0 ? "Left fan" : "Right fan") : FanitoLocalization.format("Fan %d", index + 1)) + " (rpm)"
        }
        let columns = [text("Time"), "CPU (°C)", "GPU (°C)", "SSD (°C)", text("Battery") + " (°C)"] + fans
            + [text("Fan mode"), text("Power draw") + " (W)", text("CPU usage") + " (%)", text("GPU usage") + " (%)",
               text("Top CPU app"), text("Top CPU app") + " (%)", text("Top GPU app"), text("Top GPU app") + " (%)"]
        return columns.map(escape).joined(separator: ",")
    }

    nonisolated static func row(_ entry: HistoryLogEntry, fanCount: Int) -> String {
        func number(_ value: Double?, digits: Int = 1) -> String {
            guard let value, value.isFinite else { return "" }
            return String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), value)
        }
        let parts = calendar.dateComponents([.hour, .minute, .second], from: entry.date)
        let time = day(entry.date) + String(format: " %02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        let fans = (0..<fanCount).map { entry.fans.indices.contains($0) ? number(entry.fans[$0], digits: 0) : "" }
        let columns = [time, number(entry.cpu), number(entry.gpu), number(entry.ssd), number(entry.battery)] + fans
            + [entry.mode, number(entry.watts), number(entry.cpuLoad, digits: 0), number(entry.gpuLoad, digits: 0),
               entry.busy.cpu?.title ?? "", number(entry.busy.cpu?.percent, digits: 0),
               entry.busy.gpu?.title ?? "", number(entry.busy.gpu?.percent, digits: 0)]
        return columns.map(escape).joined(separator: ",")
    }

    /// 应用名和自定义预设名里可能有逗号、引号
    private nonisolated static func escape(_ text: String) -> String {
        guard text.contains(where: { ",\"\n\r".contains($0) }) else { return text }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}
