import os
import XCTest
@testable import Fanito

/// 仅在测试进程内收发 XPC 消息，不注册或查找系统服务。
private final class AnonymousHelper: NSObject, NSXPCListenerDelegate, FanitoHelperProtocol, @unchecked Sendable {
    struct State {
        var connections: [NSXPCConnection] = []
        var resets = 0
        var writes: [[Int: Float]] = []
        var restored = 0
        var holdNextBuild = false
        var pendingReply: (@Sendable (String) -> Void)?
        var restoreFailure: String?
    }

    private let listener = NSXPCListener.anonymous()
    let state = OSAllocatedUnfairLock(initialState: State())
    let held = XCTestExpectation(description: "旧连接上的查询已到达")

    func client(timeout: TimeInterval = 2) -> FanHelperClient {
        listener.delegate = self
        listener.resume()
        let client = FanHelperClient(requestTimeout: timeout) { [self] in
            let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
            state.withLockUnchecked { $0.connections.append(connection) }
            return connection
        }
        client.onConnectionReset = { [self] in state.withLock { $0.resets += 1 } }
        return client
    }

    func stop() {
        let snapshot = state.withLock { $0 }
        snapshot.pendingReply?("late")
        snapshot.connections.forEach { $0.invalidate() }
        listener.invalidate()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: FanitoHelperProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func getBuildVersion(reply: @escaping @Sendable (String) -> Void) {
        let wait = state.withLock {
            guard $0.holdNextBuild else { return false }
            $0.holdNextBuild = false
            $0.pendingReply = reply
            return true
        }
        if wait { held.fulfill() } else { reply("42") }
    }

    func setFanTargets(_ indexes: [Int], rpms: [Float], reply: @escaping @Sendable (Bool, String?) -> Void) {
        state.withLock { $0.writes.append(Dictionary(uniqueKeysWithValues: zip(indexes, rpms))) }
        reply(true, nil)
    }

    func restoreAutomatic(reply: @escaping @Sendable (Bool, String?) -> Void) {
        let failure = state.withLock {
            $0.restored += 1
            return $0.restoreFailure
        }
        reply(failure == nil, failure)
    }
}

final class HelperClientTests: XCTestCase {
    func testOldRequestTimeoutCannotInvalidateReplacementConnection() async throws {
        let helper = AnonymousHelper()
        defer { helper.stop() }
        let client = helper.client(timeout: 0.5)
        helper.state.withLock { $0.holdNextBuild = true }
        let oldRequest = Task { try await client.runningBuild() }
        await fulfillment(of: [helper.held], timeout: 2)

        // 断连和旧请求的回复顺序不保证，先模拟断连通知，保留旧请求直到超时。
        let old = try XCTUnwrap(helper.state.withLockUnchecked { $0.connections.first })
        old.interruptionHandler?()
        let version = try await client.runningBuild()
        XCTAssertEqual(version, "42")
        old.invalidationHandler?()
        do {
            _ = try await oldRequest.value
            XCTFail("旧请求应当超时")
        } catch let error as HelperClientError {
            XCTAssertTrue(error.isTimeout)
        }
        try await client.restoreAutomatic()
        XCTAssertEqual(helper.state.withLock { $0.resets }, 1)
        XCTAssertEqual(helper.state.withLock { $0.connections.count }, 2)
    }

    func testUnresponsiveConnectionIsDiscardedAndNextRequestReconnects() async throws {
        let helper = AnonymousHelper()
        defer { helper.stop() }
        let client = helper.client(timeout: 0.5)
        helper.state.withLock { $0.holdNextBuild = true }
        do {
            _ = try await client.runningBuild()
            XCTFail("没有回复的查询不应成功")
        } catch let error as HelperClientError {
            XCTAssertTrue(error.isTimeout)
            XCTAssertTrue(error.isConnectionFailure)
        }
        let version = try await client.runningBuild()
        XCTAssertEqual(version, "42")
        XCTAssertEqual(helper.state.withLock { $0.resets }, 1)
        XCTAssertEqual(helper.state.withLock { $0.connections.count }, 2)
    }

    func testTargetsStayPairedAndRestoreRequiresConfirmation() async throws {
        let helper = AnonymousHelper()
        defer { helper.stop() }
        let client = helper.client()
        client.setExpectedFanCount(2)
        let targets: [Int: Float] = [1: 3210, 0: 1740]
        try await client.setFanTargets(targets)
        XCTAssertEqual(helper.state.withLock { $0.writes }, [targets])

        let failure = HelperControlFailure(code: .handBackRefused, fanIndex: 1, message: "still manual")
        helper.state.withLock { $0.restoreFailure = failure.encodedReply() }
        do {
            try await client.restoreAutomatic()
            XCTFail("硬件拒绝交还时，调用方必须收到具体原因")
        } catch let error as HelperClientError {
            XCTAssertEqual(error.failure, failure)
            XCTAssertFalse(error.isConnectionFailure)
        }
        XCTAssertFalse(client.restoreAutomaticBlocking(timeout: 2))
        helper.state.withLock { $0.restoreFailure = nil }
        XCTAssertTrue(client.restoreAutomaticBlocking(timeout: 2))
        XCTAssertEqual(helper.state.withLock { $0.restored }, 3)
        XCTAssertEqual(helper.state.withLock { $0.connections.count }, 1)
    }

    func testConcurrentRepliesAndLateTimeoutCanOnlyCompleteOnce() {
        let gate = ReplyGate()
        let count = OSAllocatedUnfairLock(initialState: 0)
        DispatchQueue.concurrentPerform(iterations: 16) { _ in
            gate.once { count.withLock { $0 += 1 } }
        }
        XCTAssertEqual(count.withLock { $0 }, 1)

        let timeout = ReplyGate()
        let expired = expectation(description: "没有回复时由超时完成")
        timeout.scheduleTimeout(after: 0) { expired.fulfill() }
        wait(for: [expired], timeout: 2)
        timeout.once { XCTFail("迟到的回复不能重复完成 continuation") }
    }

    func testLockoutAndSleepAreClassifiedByWireCodeOnly() {
        let cases: [(HelperControlFailure.Code, Int32?, Bool, Bool)] = [
            (.smcOperationFailed, 0x10082, true, false),
            (.smcOperationFailed, 0x10084, false, false),
            (.unlockTimeout, nil, true, false),
            (.systemSleeping, nil, false, true),
            (.invalidRequest, nil, false, false),
        ]
        for (code, result, locked, sleeping) in cases {
            let failure = HelperControlFailure(code: code, smcKey: "F0Tg", resultCode: result, message: "test")
            let error = HelperClientError(message: failure.encodedReply())
            XCTAssertEqual(error.failure, failure)
            XCTAssertEqual(error.indicatesSMCWriteLockout, locked)
            XCTAssertEqual(error.isSystemSleeping, sleeping)
        }
        for text in ["SMC lockout 0x10082", HelperControlFailure.marker + "invalid JSON"] {
            let error = HelperClientError(message: text)
            XCTAssertNil(error.failure)
            XCTAssertFalse(error.indicatesSMCWriteLockout)
            XCTAssertEqual(error.userMessage, text)
        }
    }

    func testFailureDecoderRechecksUntrustedFields() throws {
        let json = #"{"code":"SMC_OPERATION_FAILED","smcKey":"F0Tg extra","fanIndex":8,"durationMS":-1,"message":"bad"}"#
        let failure = try XCTUnwrap(HelperControlFailure.decode(reply: HelperControlFailure.marker + json))
        XCTAssertNil(failure.smcKey)
        XCTAssertNil(failure.fanIndex)
        XCTAssertEqual(failure.durationMS, 0)
        let valid = HelperControlFailure(code: .handBackRefused, smcKey: "FS! ", fanIndex: 7, message: "test")
        XCTAssertEqual(HelperControlFailure.decode(reply: valid.encodedReply())?.smcKey, "FS! ")
    }

    func testTimeoutBudgetAllowsSerialUnlockAndRollback() {
        let base = 3.0
        let unlock = FanControlTiming.manualModeUnlockDeadline + FanControlTiming.manualModeUnlockSettle
        let rollback = 3 * FanControlTiming.handBackConfirmDeadline + FanControlTiming.manualModeUnlockSettle
        func budget(_ fans: Int) -> TimeInterval {
            FanControlTiming.writeReplyTimeout(fanCount: fans, base: base)
        }
        XCTAssertGreaterThan(budget(2), base + 2 * unlock + rollback)
        XCTAssertGreaterThanOrEqual(budget(2) - budget(1), unlock)
        XCTAssertEqual(budget(0), budget(1))
        XCTAssertEqual(budget(Int.max), budget(FanControlTiming.maximumFanCount))
    }

    func testBuildComesFromEnclosingAppAndRejectsMalformedValue() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appendingPathComponent("Test.app/Contents")
        let executable = contents.appendingPathComponent("Library/LaunchServices/helper")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        XCTAssertEqual(HelperLaunchBuild.read(executableURL: executable), "unknown")
        for version in ["12.4-beta+2", "not a build", String(repeating: "1", count: 41)] {
            let data = try PropertyListEncoder().encode(["CFBundleVersion": version])
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            XCTAssertEqual(HelperLaunchBuild.read(executableURL: executable), version == "12.4-beta+2" ? version : "unknown")
        }
    }
}
