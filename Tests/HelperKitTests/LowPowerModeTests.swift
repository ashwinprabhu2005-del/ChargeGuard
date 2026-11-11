import XCTest
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// Per-source Low Power Mode management: the user's own settings are saved before the
/// first change and put back when management ends or the helper stops.
final class LowPowerModeTests: XCTestCase {
    private var h: EngineHarness!

    override func setUpWithError() throws {
        h = try EngineHarness()
        // "On battery" → on, "on AC" → off: what the onBatteryOnly policy asks for.
        h.policy.lowPowerTargetForReading = { !$0.pluggedIn }
    }

    override func tearDown() {
        h.tearDown()
    }

    private func config(_ policy: LowPowerModePolicy) -> ChargeConfig {
        var config = ChargeConfig()
        config.lowPowerMode = policy
        return config
    }

    func testOnBatteryOnlyChangesOnlyTheBatteryProfileOnce() {
        h.lowPower.perSource = LowPowerModeSettings(battery: false, ac: false)
        let engine = h.start(config: config(.onBatteryOnly))
        XCTAssertEqual(h.lowPower.scopes, [.battery])
        XCTAssertEqual(h.lowPower.setCalls, [true])
        XCTAssertEqual(h.lowPower.perSource, LowPowerModeSettings(battery: true, ac: false))

        // Unplugging: macOS switches by itself, no pmset run per plug event.
        h.battery.current = .preview(percent: 70, charging: false, plugged: false)
        h.lowPower.onAC = false
        h.lowPower.enabled = true
        engine.evaluate(.powerSource)
        h.battery.current = .preview(percent: 70, charging: true, plugged: true)
        h.lowPower.onAC = true
        h.lowPower.enabled = false
        engine.evaluate(.powerSource)
        XCTAssertEqual(h.lowPower.setCalls, [true])
    }

    func testUserSettingsAreSavedAndRestoredWhenManagementEnds() throws {
        h.lowPower.perSource = LowPowerModeSettings(battery: true, ac: false)   // user: "only on battery"
        h.policy.lowPowerTargetForReading = { _ in true }                      // policy: always on
        let engine = h.start(config: config(.alwaysOn))
        XCTAssertEqual(h.lowPower.scopes, [.ac], "only the profile that differs is changed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: h.dir.paths.lowPowerBaselinePath))

        var unmanaged = engine.status.config
        unmanaged.lowPowerMode = .unmanaged
        XCTAssertTrue(engine.handle(.set(unmanaged)).ok)
        XCTAssertEqual(h.lowPower.perSource, LowPowerModeSettings(battery: true, ac: false), "user's own settings back")
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.dir.paths.lowPowerBaselinePath))
        XCTAssertTrue(h.logs.contains("restored to the user's own"))

        engine.evaluate(.timer)
        XCTAssertEqual(h.lowPower.setCalls.count, 2, "nothing more to do once restored")
    }

    func testSettingsAreRestoredWhenTheHelperStops() {
        h.lowPower.perSource = LowPowerModeSettings(battery: false, ac: false)
        h.policy.lowPowerTargetForReading = { _ in true }
        let engine = h.start(config: config(.alwaysOn))
        XCTAssertEqual(h.lowPower.perSource, LowPowerModeSettings(battery: true, ac: true))
        engine.shutdown(reason: "SIGTERM")
        XCTAssertEqual(h.lowPower.perSource, LowPowerModeSettings(battery: false, ac: false))
        XCTAssertEqual(h.lowPower.scopes, [.all, .all])
    }

    func testBaselineSurvivesARestart() {
        h.lowPower.perSource = LowPowerModeSettings(battery: false, ac: false)
        h.policy.lowPowerTargetForReading = { _ in true }
        let first = h.start(config: config(.alwaysOn))
        _ = first   // crash: no shutdown, the forced values stay

        // The restarted helper must not mistake its own forced values for the user's.
        let manager = LowPowerModeManager(controller: h.lowPower, dryRun: false, logger: h.logger,
                                          baselinePath: h.dir.paths.lowPowerBaselinePath)
        XCTAssertEqual(manager.baseline, LowPowerModeSettings(battery: false, ac: false))
        manager.restoreUserSettings(now: h.clock.now, reason: "test", force: true)
        XCTAssertEqual(h.lowPower.perSource, LowPowerModeSettings(battery: false, ac: false))
    }

    func testDryRunNeverChangesOrRecordsAnything() {
        h.policy.lowPowerTargetForReading = { _ in true }
        let engine = h.start(config: config(.alwaysOn), dryRun: true)
        engine.shutdown(reason: "test")
        XCTAssertEqual(h.lowPower.setCalls, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: h.dir.paths.lowPowerBaselinePath))
    }

    func testUnreadableSettingsAreReportedAndNotGuessed() {
        h.lowPower.settingsUnavailable = true
        let engine = h.start(config: config(.onBatteryOnly))
        XCTAssertEqual(h.lowPower.setCalls, [])
        XCTAssertTrue(engine.status.lastError?.contains("Could not read the Low Power Mode settings") ?? false)
    }

    func testChangesPerSource() {
        typealias S = LowPowerModeSettings
        XCTAssertEqual(LowPowerModeManager.changes(from: S(battery: false, ac: false), to: S(battery: true, ac: true)),
                       [.init(enabled: true, scope: .all)])
        XCTAssertEqual(LowPowerModeManager.changes(from: S(battery: false, ac: false), to: S(battery: true, ac: false)),
                       [.init(enabled: true, scope: .battery)])
        XCTAssertEqual(LowPowerModeManager.changes(from: S(battery: true, ac: true), to: S(battery: true, ac: false)),
                       [.init(enabled: false, scope: .ac)])
        XCTAssertEqual(LowPowerModeManager.changes(from: S(battery: true, ac: false), to: S(battery: false, ac: true)),
                       [.init(enabled: false, scope: .battery), .init(enabled: true, scope: .ac)])
        XCTAssertEqual(LowPowerModeManager.changes(from: S(battery: true, ac: nil), to: S(battery: true, ac: nil)), [])
    }

    func testPMSetCustomOutputIsParsed() {
        let output = """
        Battery Power:
         Sleep On Power Button 1
         lowpowermode         1
         standby              1
        AC Power:
         Sleep On Power Button 1
         lowpowermode         0
         sleep                1
        """
        XCTAssertEqual(PMSetLowPowerMode.parseCustomSettings(output), LowPowerModeSettings(battery: true, ac: false))
        XCTAssertEqual(PMSetLowPowerMode.parseCustomSettings("AC Power:\n lowpowermode 1\n"),
                       LowPowerModeSettings(battery: nil, ac: true))
        XCTAssertEqual(PMSetLowPowerMode.parseCustomSettings(""), LowPowerModeSettings())
        XCTAssertEqual(PMSetLowPowerMode.arguments(enabled: true, scope: .battery), ["-b", "lowpowermode", "1"])
        XCTAssertEqual(PMSetLowPowerMode.arguments(enabled: false), ["-a", "lowpowermode", "0"])
    }

    func testLiveSettingsCanBeRead() {
        // Read-only `pmset -g custom`; laptops list a battery profile.
        let settings = PMSetLowPowerMode().settings()
        XCTAssertNotNil(settings?.ac)
    }
}
