import XCTest
@testable import Fanito

final class SystemPowerTests: XCTestCase {
    func testScreenOffAndEarlyWakeDontTriggerHandBackOrReapply() {
        var machine = SystemPowerStateMachine()
        XCTAssertNil(machine.handle(capabilities: [.cpu, .network]))
        XCTAssertNil(machine.handle(capabilities: [.earlyWake]))
        XCTAssertEqual(machine.handle(capabilities: []), .willSleep)
        XCTAssertNil(machine.handle(capabilities: [.disk]))
        XCTAssertNil(machine.handle(capabilities: [.earlyWake, .cpu, .video]))
        XCTAssertEqual(machine.handle(capabilities: [.cpu]), .didWake(.dark))
        XCTAssertNil(machine.handle(capabilities: [.cpu, .disk]))
        XCTAssertEqual(machine.handle(capabilities: [.cpu, .video]), .didWake(.full))
        XCTAssertNil(machine.handle(capabilities: [.cpu, .video]))
    }

    func testDarkWakeCanGoBackToSleepBeforeFullWake() {
        var machine = SystemPowerStateMachine()
        XCTAssertEqual(machine.handle(capabilities: []), .willSleep)
        XCTAssertEqual(machine.handle(capabilities: [.cpu, .network]), .didWake(.dark))
        XCTAssertEqual(machine.handle(capabilities: []), .willSleep)
        XCTAssertEqual(machine.handle(capabilities: [.cpu, .video]), .didWake(.full))
    }

    func testPowerEventsAreHandledBeforeAcknowledgementAndStopReleasesOnce() throws {
        let port = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        var actions = [String]()
        var callback: ((UInt32, UInt32) -> Void)?
        let api = IOPMConnectionAPI(
            create: { _, mask, output in
                XCTAssertEqual(mask & 3, 3)
                output.pointee = port
                return 0
            },
            setNotification: { connection, context, handler in
                callback = { token, mask in handler(context, connection, token, mask) }
                return 0
            },
            scheduleWithRunLoop: { _, _, _ in actions.append("schedule"); return 0 },
            unscheduleFromRunLoop: { _, _, _ in actions.append("unschedule"); return 0 },
            acknowledgeEvent: { _, token in actions.append("ack \(token)"); return 0 },
            release: { _ in actions.append("release"); return 0 }
        )
        let observer = SystemPowerObserver(name: "FanitoTests", capabilityAPI: api) { event in
            actions.append(event == .willSleep ? "sleep" : "wake")
        }
        XCTAssertTrue(observer.start())
        XCTAssertTrue(observer.start())
        let send = try XCTUnwrap(callback)
        send(1, 0)
        send(2, 0)
        send(0, 3)
        observer.stop()
        observer.stop()
        XCTAssertEqual(actions, ["schedule", "sleep", "ack 1", "ack 2", "wake", "unschedule", "release"])
    }

    func testLegacyPowerMessagesDoNotConfuseSleepPermissionWithSleep() {
        var events = [SystemPowerEvent]()
        var acknowledgements = [Int]()
        let observer = SystemPowerObserver(
            name: "FanitoTests", capabilityAPI: nil,
            allowPowerChange: { _, id in acknowledgements.append(id) },
            onEvent: { events.append($0) }
        )
        observer.handleLegacyMessage(0xE000_0270, argument: UnsafeMutableRawPointer(bitPattern: 12))
        XCTAssertTrue(events.isEmpty)
        observer.handleLegacyMessage(0xE000_0280, argument: UnsafeMutableRawPointer(bitPattern: 13))
        observer.handleLegacyMessage(0xE000_0300, argument: nil)
        observer.handleLegacyMessage(0, argument: nil)
        XCTAssertEqual(acknowledgements, [12, 13])
        XCTAssertEqual(events, [.willSleep, .didWake(.full)])
    }
}
