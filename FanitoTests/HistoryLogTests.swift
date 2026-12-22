import XCTest
@testable import Fanito

@MainActor
final class HistoryLogTests: XCTestCase {
    private var directory: URL!
    private var log: HistoryLog!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        log = HistoryLog(directory: directory)
    }

    override func tearDown() async throws {
        log.flush()
        log = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func date(_ day: Int, _ hour: Int = 12) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    private func entry(_ date: Date, cpu: Double? = 71.26, fans: [Double?] = [2511, 2724], app: String = "Xcode") -> HistoryLogEntry {
        HistoryLogEntry(date: date, cpu: cpu, gpu: 54, ssd: 38, battery: 31, fans: fans, mode: "Balanced",
                        watts: 42.6, cpuLoad: 63, gpuLoad: 12,
                        busy: BusyApps(cpu: BusyApp(name: app, percent: 61), gpu: nil))
    }

    private func files() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).sorted()
    }

    private func lines(_ day: String) throws -> [String] {
        let text = try String(contentsOf: directory.appendingPathComponent(HistoryLog.fileName(day)), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    func testNothingIsWrittenWhileOff() {
        log.record(entry(date(21)), at: 0)
        log.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testRowsFollowTheChosenPaceAndSplitByDay() throws {
        log.setMode(.daily)
        for (moment, uptime) in [(date(21), 0.0), (date(21), 5), (date(21), 9.8), (date(22, 0), 20)] {
            log.record(entry(moment), at: uptime)
        }
        log.flush()
        XCTAssertEqual(try lines("2026-12-21").count, 4, "表头、两行和末尾换行：隔 5 秒那次还没到点")
        XCTAssertEqual(try lines("2026-12-22").count, 3)
    }

    func testMissingFanAndAwkwardNamesKeepColumnsAligned() throws {
        log.setMode(.daily)
        log.record(entry(date(21)), at: 0)
        log.record(entry(date(21), cpu: nil, fans: [2600], app: "Foo, \"Bar\""), at: 10)
        log.flush()
        let written = try lines("2026-12-21")
        let first = written[1].components(separatedBy: ","), header = written[0].components(separatedBy: ",")
        XCTAssertEqual(header.count, first.count)
        XCTAssertEqual(Array(first[1...7]), ["71.3", "54.0", "38.0", "31.0", "2511", "2724", "Balanced"])
        XCTAssertTrue(written[2].contains(",,54.0,38.0,31.0,2600,,Balanced,42.6,63,12,\"Foo, \"\"Bar\"\"\",61,,"), written[2])
    }

    func testHalfWrittenLastLineDoesNotSwallowTheNextRow() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("header\n2026-12-21 11:59".utf8).write(to: directory.appendingPathComponent(HistoryLog.fileName("2026-12-21")))
        log.setMode(.daily)
        log.record(entry(date(21)), at: 0)
        log.flush()
        let written = try lines("2026-12-21")
        XCTAssertEqual(written[1], "2026-12-21 11:59")
        XCTAssertTrue(written[2].hasPrefix("2026-12-21 12:00:00,71.3"), written[2])
    }

    func testOnlyExpiredLogsAreRemovedAndTurningOffKeepsEverything() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in ["Fanito 2026-12-14.csv", "Fanito 2026-12-15.csv", "Fanito 2026-12-14 copy.csv", "notes.csv"] {
            try Data("x\n".utf8).write(to: directory.appendingPathComponent(name))
        }
        XCTAssertFalse(log.mayDelete(under: .daily, today: date(21)))
        XCTAssertTrue(log.mayDelete(under: .detailed, today: date(21)))

        log.setMode(.detailed)
        log.setMode(nil)
        log.record(entry(date(21)), at: 0)
        log.flush()
        XCTAssertEqual(files().count, 4, "关掉记录不删已有的文件")

        log.setMode(.detailed)
        log.record(entry(date(21)), at: 0)
        log.flush()
        XCTAssertEqual(files(), ["Fanito 2026-12-14 copy.csv", "Fanito 2026-12-15.csv", "Fanito 2026-12-21.csv", "notes.csv"])
    }

    func testUnreadableFolderStillAsksBeforeShorteningRetention() throws {
        XCTAssertFalse(log.mayDelete(under: .detailed), "还没记过，不用问")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path) }
        XCTAssertTrue(log.mayDelete(under: .detailed))
    }

    func testWriteFailureIsReportedAndClearsOnceWritable() async throws {
        // 目录位置被一个普通文件占住，写不进去
        try Data().write(to: directory)
        log.setMode(.daily)
        log.record(entry(date(21)), at: 0)
        try await waitUntil { self.log.failure != nil }
        try FileManager.default.removeItem(at: directory)
        log.record(entry(date(21)), at: 10)
        try await waitUntil { self.log.failure == nil && self.log.stats.days == 1 }
        XCTAssertGreaterThan(log.stats.bytes, 0)
    }

    // MARK: 谁最忙

    func testGPUTimeIsCreditedToTheMainAppAndIgnoresReusedProcessIDs() {
        let percents = BusyAppReader.gpuPercents(from: [2: 1_000_000_000, 3: 500, 4: 9_000_000_000],
                                                 to: [2: 5_000_000_000, 4: 1_000, 5: 8_000_000_000], seconds: 10)
        XCTAssertEqual(percents, [2: 40], "没有上一次读数、或累计值变小的进程这一轮不算")
        XCTAssertEqual(BusyAppReader.gpuPercents(from: [2: 0], to: [2: 60_000_000_000], seconds: 300), [:],
                       "停了几分钟再采，差值是整段平均，不是现在的占用")

        let chrome = "/Applications/Google Chrome.app"
        let samples = [
            ProcessCPU.Sample(pid: 1, percent: 200, path: "/Applications/Xcode.app/Contents/MacOS/Xcode"),
            ProcessCPU.Sample(pid: 2, percent: 10, path: "\(chrome)/Contents/Helpers/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)"),
        ]
        let apps = BusyAppReader.busiest(samples, gpu: percents, cores: 8)
        XCTAssertEqual(apps.cpu?.name, "Xcode")
        XCTAssertEqual(apps.cpu?.percent, 25)
        XCTAssertEqual(apps.gpu, BusyApp(name: "Google Chrome", iconPath: chrome, percent: 40))
    }

    func testBusyProcessLookupKeepsRootProcessesAndRequestedIdleOnes() throws {
        // 1 号进程平时占用为 0，点名要查时也得带上路径
        let samples = try XCTUnwrap(ProcessCPU.readBusySamples { [1] })
        XCTAssertEqual(samples.first { $0.pid == 1 }?.path, "/sbin/launchd")
        XCTAssertGreaterThan(samples.count, 1)
    }

    func testReaderFindsTheBusiestAppOnThisMac() async throws {
        let apps = await BusyAppReader().read()
        let cpu = try XCTUnwrap(apps?.cpu)
        XCTAssertFalse(cpu.name.isEmpty)
        XCTAssertGreaterThan(cpu.percent, 0)
        XCTAssertLessThanOrEqual(cpu.percent, 100)
        XCTAssertNil(apps?.gpu, "GPU 要两次读数才有占用率")
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("等待历史记录状态超时") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}
