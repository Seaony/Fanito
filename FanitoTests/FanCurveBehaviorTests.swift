import XCTest
@testable import Fanito

@MainActor
final class FanCurveBehaviorTests: XCTestCase {
    // 这段直线每升高 1°C 增加 1 个百分点，方便区分温度滞后和步长限制。
    private let linear = FanCurveProfile(sensor: .cpu, points: [
        FanCurvePoint(celsius: 40, percent: 20),
        FanCurvePoint(celsius: 80, percent: 60),
    ])

    func testLargeChangesRampBothWaysExceptOnFirstOrForcedApplication() {
        func target(_ temperature: Double, from previous: Double?, force: Bool = false) -> Double {
            FanCurveControlTarget.percent(profile: linear, temperature: temperature, previous: previous, force: force)
        }
        XCTAssertEqual(target(90, from: 40), 45)
        XCTAssertEqual(target(30, from: 40), 35)
        XCTAssertEqual(target(90, from: nil), 60)
        XCTAssertEqual(target(40, from: 60, force: true), 20)
    }

    func testCoolingHysteresisHoldsSmallDropsWithoutDelayingHeating() {
        func target(_ temperature: Double) -> Double {
            FanCurveControlTarget.percent(profile: linear, temperature: temperature, previous: 40, force: false)
        }
        XCTAssertEqual(target(59), 40, accuracy: 1e-8)
        XCTAssertEqual(target(55), 37, accuracy: 1e-8)
        XCTAssertEqual(target(63), 43, accuracy: 1e-8)
    }

    func testDeadbandSuppressesJitterButStillReachesCustomLimits() {
        func writes(_ target: Double, from previous: Double?, force: Bool = false) -> Bool {
            FanCurveControlTarget.shouldApply(target: target, previous: previous, profile: linear, force: force)
        }
        XCTAssertTrue(writes(40, from: nil))
        XCTAssertFalse(writes(41.9, from: 40))
        XCTAssertTrue(writes(38, from: 40))
        XCTAssertTrue(writes(42.0.nextDown, from: 40))
        XCTAssertTrue(writes(20, from: 21))
        XCTAssertTrue(writes(60, from: 59))
        XCTAssertFalse(writes(60, from: 60))
        XCTAssertTrue(writes(60, from: 60, force: true))
    }

    func testChipSelectionUsesOnlyAvailableChipReadings() {
        var reading = FanTemperatureReading(cpuCelsius: 52, gpuCelsius: 67, ssdCelsius: 75, batteryCelsius: 34)
        XCTAssertEqual(FanCurveSensor.maxChip.temperature(in: reading), 67)
        XCTAssertEqual(FanCurveSensor.cpu.temperature(in: reading), 52)
        XCTAssertEqual(FanCurveSensor.battery.temperature(in: reading), 34)
        reading.gpuCelsius = nil
        XCTAssertEqual(FanCurveSensor.maxChip.temperature(in: reading), 52)
        XCTAssertNil(FanCurveSensor.gpu.temperature(in: reading))
        reading.cpuCelsius = nil
        XCTAssertNil(FanCurveSensor.maxChip.temperature(in: reading))
    }

    func testStaleSSDIsUnavailableForControlButRemainsVisibleWhenSelected() {
        var sample = SystemSnapshot()
        sample.power.cpuTemperatureCelsius = 72
        sample.driveHealth = DriveHealth(temperatureCelsius: 49, temperatureIsStale: true)
        let stale = FanTemperatureReading(snapshot: sample)
        XCTAssertNil(FanCurveSensor.ssd.temperature(in: stale))
        XCTAssertFalse(FanCurveSensor.selectable(reading: stale, current: .cpu).contains(.ssd))
        XCTAssertTrue(FanCurveSensor.selectable(reading: stale, current: .ssd).contains(.ssd))

        sample.driveHealth = DriveHealth(temperatureCelsius: 53)
        let recovered = FanTemperatureReading(snapshot: sample)
        XCTAssertEqual(FanCurveSensor.ssd.temperature(in: recovered), 53)
        XCTAssertTrue(FanCurveSensor.selectable(reading: recovered, current: .cpu).contains(.ssd))
    }

    func testInsertAndRemovePreserveNeighborsAndRoundTheDisplayedMidpoint() throws {
        let left = FanCurvePoint(celsius: 40, percent: 0)
        let right = FanCurvePoint(celsius: 55, percent: 15)
        let curve = FanCurveProfile(sensor: .gpu, points: [left, right])
        let edited = try XCTUnwrap(curve.insertingPoint(after: left.id))
        XCTAssertEqual(edited.points.map(\.celsius), [40, 48, 55])
        XCTAssertEqual(edited.points.map(\.percent), [0, 8, 15])
        XCTAssertEqual(edited.removingPoint(edited.points[1].id), curve)
        XCTAssertNil(curve.removingPoint(left.id))
    }

    func testInsertRespectsOneDegreeSpacingAndUpperBoundary() throws {
        let left = FanCurvePoint(celsius: 97, percent: 70)
        let right = FanCurvePoint(celsius: 98, percent: 75)
        let curve = FanCurveProfile(sensor: .cpu, points: [left, right])
        XCTAssertNil(curve.insertingPoint(after: left.id))
        let edited = try XCTUnwrap(curve.insertingPoint(after: right.id))
        let last = try XCTUnwrap(edited.points.last)
        XCTAssertEqual(last.celsius, 100)
        XCTAssertEqual(last.percent, 75)
        XCTAssertNil(edited.insertingPoint(after: last.id))
    }

    func testDraggingAcrossANeighborPreservesIdentityAndAvoidsCollisions() {
        let moving = linear.points[0]
        let stationary = linear.points[1]
        let temperature = FanCurveEditing.freeCelsius(requested: 79.8, current: moving.celsius, occupied: [80])
        let moved = FanCurveEditing.replacing(moving.id, celsius: temperature, percent: 65, in: linear).sanitized()
        XCTAssertEqual(moved.points, [stationary, FanCurvePoint(id: moving.id, celsius: 81, percent: 65)])
        XCTAssertEqual(FanCurveEditing.celsiusRange(in: moved.points, at: 1), 81...100)
        XCTAssertEqual(FanCurveEditing.freeCelsius(requested: 80, current: 81, occupied: [80]), 79)
        XCTAssertEqual(FanCurveEditing.freeCelsius(requested: 101, current: 81, occupied: [99, 100]), 98)
    }

    func testInvalidSavedPointsStayWithinBoundsAndRemainEditable() {
        let curve = FanCurveProfile(sensor: .ssd, points: [
            FanCurvePoint(celsius: 101, percent: 120),
            FanCurvePoint(celsius: 22, percent: -10),
            FanCurvePoint(celsius: 99.9, percent: 75),
        ]).sanitized()
        XCTAssertEqual(curve.points.map(\.celsius), [30, 99, 100])
        XCTAssertEqual(Set(curve.points.map(\.percent)), [0, 75, 100])
        XCTAssertEqual(curve.sanitized(), curve)
    }

    func testRPMUsesEachFansRangeAndClampsStoppedOrOutOfRangeReadings() {
        XCTAssertEqual(FanController.rpm(forPercent: 25, minimumRPM: 1200, maximumRPM: 5000), 2150)
        XCTAssertEqual(FanRPMScale.rpm(forPercent: 25, minimumRPM: 1500, maximumRPM: 5500), 2500)
        XCTAssertEqual(FanController.percent(forRPM: 2150, minimumRPM: 1200, maximumRPM: 5000), 25)
        XCTAssertEqual(FanRPMScale.percent(forRPM: 0, minimumRPM: 1200, maximumRPM: 5000), 0)
        XCTAssertEqual(FanRPMScale.percent(forRPM: 5600, minimumRPM: 1200, maximumRPM: 5000), 100)
        XCTAssertEqual(FanRPMScale.percent(forRPM: 2000, minimumRPM: 1200, maximumRPM: 1200), 0)
    }
}
