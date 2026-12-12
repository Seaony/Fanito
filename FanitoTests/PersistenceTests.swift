import XCTest
@testable import Fanito

@MainActor
final class PersistenceTests: XCTestCase {
    private let suite = "com.seaony.FanitoTests.persistence"
    private var defaults: UserDefaults!

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testDamagedEntryDoesNotDiscardOtherSavedPresetsOrOverwriteSource() throws {
        let first = CustomCoolingPreset(name: "A", curve: BuiltInCoolingPreset.quiet.factoryCurve)
        let second = CustomCoolingPreset(name: "B", curve: BuiltInCoolingPreset.strong.factoryCurve)
        let records = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode([first, second])) as? [[String: Any]])
        var duplicate = records[0]
        duplicate["name"] = "duplicate"
        let payload: [String: Any] = [
            "version": 1,
            "presets": [records[0], ["name": "bad"], duplicate, records[1]],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)
        defaults.set(data, forKey: FanPreferenceKey.customPresets)
        let saved = CustomCoolingPresetStore.load(defaults: defaults)
        XCTAssertEqual(saved.map(\.id), [first.id, second.id])
        XCTAssertEqual(saved.map(\.name), ["A", "B"])
        XCTAssertEqual(saved.map(\.curve), [first.curve, second.curve])
        XCTAssertEqual(defaults.data(forKey: FanPreferenceKey.customPresets), data)
    }

    func testUnknownOrVanishedPresetNeverTakesControlAtStartup() {
        for token in ["builtin:gone", "custom:bad-id", "custom:\(UUID())", "invalid", "future:strong"] {
            defaults.set("preset:" + token, forKey: FanPreferenceKey.lastMode)
            let helper = FakeHelper()
            let controller = FanController(helper: helper, serviceManager: FakeServiceManager(), defaults: defaults)
            XCTAssertEqual(controller.mode, .automatic, token)
            XCTAssertTrue(helper.writes.isEmpty)
        }
    }

    func testServiceVersionAndMoveAreIndependentReasonsToRegister() {
        let manager = FanServiceManager(defaults: defaults)
        XCTAssertFalse(manager.needsReRegistration(runningBuild: nil))
        manager.markCurrentBundleRegistered()
        XCTAssertFalse(manager.needsReRegistration(runningBuild: FanServiceManager.currentBuild))
        XCTAssertFalse(manager.needsReRegistration(runningBuild: "unknown"))
        XCTAssertTrue(manager.needsReRegistration(runningBuild: FanServiceManager.currentBuild + "1"))
        defaults.set("/old/Fanito.app", forKey: "fan.service.registeredPath")
        XCTAssertTrue(manager.needsReRegistration(runningBuild: FanServiceManager.currentBuild))
        XCTAssertTrue(manager.needsReRegistration(runningBuild: "unknown"))
    }

    func testInterruptedServiceUsesRegistrationHistoryOnlyWhenBuildIsMissing() {
        let manager = FanServiceManager(defaults: defaults)
        defaults.set(Bundle.main.bundlePath, forKey: "fan.service.registeredPath")
        XCTAssertTrue(manager.needsReRegistration(runningBuild: nil), "旧版只记录了路径")
        XCTAssertFalse(manager.needsReRegistration(runningBuild: FanServiceManager.currentBuild))
        manager.markCurrentBundleRegistered()
        XCTAssertFalse(manager.needsReRegistration(runningBuild: nil))
        defaults.set("previous", forKey: "fan.service.registeredBuild")
        XCTAssertTrue(manager.needsReRegistration(runningBuild: nil))
        XCTAssertFalse(manager.needsReRegistration(runningBuild: FanServiceManager.currentBuild))
    }

    func testInstalledUpgradeClearsOldUpdateHintAndUsesNumericVersionOrdering() {
        XCTAssertEqual(UpdateController.pendingVersion("1.10.0", installed: "1.9.5"), "1.10.0")
        XCTAssertNil(UpdateController.pendingVersion("1.10.0", installed: "1.10.0"))
        XCTAssertNil(UpdateController.pendingVersion("1.9.5", installed: "1.10.0"))
        XCTAssertNil(UpdateController.pendingVersion(nil, installed: "1.10.0"))
    }
}
