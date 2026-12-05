import XCTest
@testable import OpenYoink

/// Trigger defaults and persistence in SettingsStore, and the mapping from
/// TriggerSensitivity to edge-trigger parameters.
@MainActor
final class TriggerSettingsTests: XCTestCase {
    private func makeSuite() throws -> (defaults: UserDefaults, name: String) {
        let name = "OpenYoinkTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        return (defaults, name)
    }

    func testEdgeMappings_higherSensitivityMeansEasierTrigger() {
        XCTAssertGreaterThan(TriggerSensitivity.low.edgeDwellTime,
                             TriggerSensitivity.medium.edgeDwellTime)
        XCTAssertGreaterThan(TriggerSensitivity.medium.edgeDwellTime,
                             TriggerSensitivity.high.edgeDwellTime)
        XCTAssertLessThan(TriggerSensitivity.low.edgeBandWidth,
                          TriggerSensitivity.medium.edgeBandWidth)
        XCTAssertLessThan(TriggerSensitivity.medium.edgeBandWidth,
                          TriggerSensitivity.high.edgeBandWidth)
    }

    func testEdgeMappings_dragTunedValues() {
        XCTAssertEqual(TriggerSensitivity.low.edgeDwellTime, 0.4)
        XCTAssertEqual(TriggerSensitivity.medium.edgeDwellTime, 0.2)
        XCTAssertEqual(TriggerSensitivity.high.edgeDwellTime, 0.1)
        XCTAssertEqual(TriggerSensitivity.low.edgeBandWidth, 6)
        XCTAssertEqual(TriggerSensitivity.medium.edgeBandWidth, 10)
        XCTAssertEqual(TriggerSensitivity.high.edgeBandWidth, 16)
    }

    func testDefaults_matchSlimConfiguration() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        XCTAssertTrue(store.hotKeyEnabled)
        XCTAssertFalse(store.edgeTriggerEnabled)
        XCTAssertEqual(store.edgeTriggerSensitivity, .medium)
        XCTAssertEqual(store.hotKeyShortcut, .default)
        XCTAssertEqual(store.ignoredAppBundleIDs, [])
        XCTAssertEqual(store.dragAutoAppearMode, .edgeOnly)
        XCTAssertTrue(store.autoHideWhenEmpty)
    }

    func testTriggerSettings_persistAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.hotKeyEnabled = false
        store.edgeTriggerEnabled = true
        store.edgeTriggerSensitivity = .low
        store.hotKeyShortcut = SettingsStore.HotKeyShortcut(
            keyCode: 3, command: true, shift: false, option: true, control: false
        )
        store.ignoredAppBundleIDs = ["com.apple.safari"]

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.hotKeyEnabled)
        XCTAssertTrue(reloaded.edgeTriggerEnabled)
        XCTAssertEqual(reloaded.edgeTriggerSensitivity, .low)
        XCTAssertEqual(reloaded.hotKeyShortcut,
                       SettingsStore.HotKeyShortcut(keyCode: 3, command: true,
                                                    shift: false, option: true, control: false))
        XCTAssertEqual(reloaded.ignoredAppBundleIDs, ["com.apple.safari"])
    }

    func testLegacyInvalidSensitivity_fallsBackToMedium() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set("garbage", forKey: "OpenYoink.edgeTriggerSensitivity")

        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.edgeTriggerSensitivity, .medium)
    }

    func testUXSettings_persistAcrossInstances() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        let store = SettingsStore(defaults: defaults)
        store.dragAutoAppearMode = .edgeOnly
        store.autoHideWhenEmpty = false

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.dragAutoAppearMode, .edgeOnly)
        XCTAssertFalse(reloaded.autoHideWhenEmpty)
    }

    func testDragAutoAppearMode_invalidPersistedValue_fallsBackToEdgeOnly() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set("garbage", forKey: "OpenYoink.dragAutoAppearMode")
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.dragAutoAppearMode, .edgeOnly)
    }

    func testDragAutoAppearMode_legacyEdgeTriggerEnabled_migratesToEdgeOnly() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(true, forKey: "OpenYoink.edgeTriggerEnabled")
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.dragAutoAppearMode, .edgeOnly)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.dragAutoAppearMode, .edgeOnly)
    }

    func testDragAutoAppearMode_explicitModeWinsOverLegacyFlag() throws {
        let (defaults, name) = try makeSuite()
        defer { defaults.removePersistentDomain(forName: name) }

        defaults.set(true, forKey: "OpenYoink.edgeTriggerEnabled")
        defaults.set("off", forKey: "OpenYoink.dragAutoAppearMode")
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.dragAutoAppearMode, .off)
    }
}
