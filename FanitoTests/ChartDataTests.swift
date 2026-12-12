import XCTest
@testable import Fanito

@MainActor
final class ChartDataTests: XCTestCase {
    func testMemoryHoverDistinguishesBothRowsInSameColumn() {
        let size = CGSize(width: 158, height: 24)
        XCTAssertEqual(MemoryCellsGraphic.cellIndex(at: CGPoint(x: 44, y: 6), in: size), 8)
        XCTAssertEqual(MemoryCellsGraphic.cellIndex(at: CGPoint(x: 44, y: 18), in: size), 9)
        XCTAssertEqual(MemoryCellsGraphic.cellIndex(at: CGPoint(x: 158, y: 24), in: size), 31)
    }

    func testMenuGraphKeepsLast18ValidSamplesInOrder() {
        let history = (0..<50).map { index in
            SystemMonitor.ThermalSample(
                date: Date(timeIntervalSince1970: Double(index)),
                cpu: index.isMultiple(of: 2) ? Double(index) : nil,
                fanRPM: []
            )
        }
        var visited = 0
        let result = MenuBarStrip.Item.recentValues(history) { sample in
            visited += 1
            return sample.cpu
        }
        XCTAssertEqual(result, Array(history.compactMap(\.cpu).suffix(18)))
        XCTAssertEqual(visited, 36)
        XCTAssertEqual(MenuBarStrip.Item.recentValues(Array(history.prefix(3)), value: \.cpu), [0, 2])
    }

    func testFactoryCurvePointIDsRemainStableAcrossEdits() {
        for (ordinal, preset) in BuiltInCoolingPreset.allCases.enumerated() {
            let original = preset.factoryCurve
            for (index, point) in original.points.enumerated() {
                XCTAssertEqual(point.id.uuidString, String(format: "F4A00000-%04X-4000-8000-%012X", ordinal, index))
            }
            var edited = original
            edited.points[0].percent = 90
            XCTAssertEqual(preset.factoryCurve, original)
        }
    }

    func testCurveInterpolationAtEdgesTurnsAndPlateaus() {
        let temperatures = [30.0, 40, 47.5, 62.5, 77.5, 90, 100]
        let balanced = BuiltInCoolingPreset.balanced.factoryCurve
        XCTAssertEqual(temperatures.map(balanced.percent(at:)), [0, 0, 8.4375, 30.125, 69.1875, 85, 85])

        let custom = FanCurveProfile(sensor: .cpu, points: [
            FanCurvePoint(celsius: 35, percent: 5),
            FanCurvePoint(celsius: 45, percent: 75),
            FanCurvePoint(celsius: 55, percent: 35),
            FanCurvePoint(celsius: 65, percent: 35),
            FanCurvePoint(celsius: 85, percent: 100),
        ])
        XCTAssertEqual(temperatures.map(custom.percent(at:)), [5, 48.75, 68.75, 35, 69.912109375, 100, 100])
    }
}
