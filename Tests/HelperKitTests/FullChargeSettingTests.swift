import XCTest
import BatteryKit
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// "Skip macOS's full charges": the helper stores stand-in dates for macOS's battery check while
/// the switch is on, removes them when it is off, and says when a restart is still needed.
final class FullChargeSettingTests: XCTestCase {
    private var h: EngineHarness!

    override func setUpWithError() throws {
        h = try EngineHarness()
    }

    override func tearDown() {
        h.tearDown()
    }

    private func config(skip: Bool, limit: Int = 60, control: Bool = true) -> ChargeConfig {
        var c = ChargeConfig()
        c.chargeLimit = limit
        c.controlEnabled = control
        c.skipMacOSFullCharges = skip
        return c
    }

    func testOffByDefaultNothingIsWritten() {
        let engine = h.start()
        XCTAssertEqual(h.gaugeCheck.writes, [])
        XCTAssertEqual(engine.status.fullChargeSkip, FullChargeSkipStatus(stored: false, needsRestart: false))
    }

    func testSwitchingItOnStoresItAndAsksForARestartUntilTheMacHasRestarted() {
        let engine = h.start()
        XCTAssertTrue(engine.handle(.set(config(skip: true))).ok)
        XCTAssertEqual(h.gaugeCheck.writes, [true])
        XCTAssertEqual(engine.status.fullChargeSkip?.stored, true)
        XCTAssertEqual(engine.status.fullChargeSkip?.needsRestart, true)

        h.clock.advance(by: 60)
        engine.evaluate(.timer)
        XCTAssertEqual(h.gaugeCheck.writes, [true], "written once, not at every evaluation")

        h.gaugeCheck.boot = h.clock.now                    // restarted
        engine.evaluate(.timer)
        XCTAssertEqual(engine.status.fullChargeSkip, FullChargeSkipStatus(stored: true, needsRestart: false))
    }

    func testSwitchingItOffOrTurningChargeControlOffRemovesIt() {
        let engine = h.start(config: config(skip: true))
        XCTAssertTrue(h.gaugeCheck.storedValue)
        XCTAssertTrue(engine.handle(.set(config(skip: false))).ok)
        XCTAssertFalse(h.gaugeCheck.storedValue)
        XCTAssertEqual(engine.status.fullChargeSkip?.needsRestart, true, "macOS still has the old value until it restarts")

        XCTAssertTrue(engine.handle(.set(config(skip: true))).ok)
        XCTAssertTrue(engine.handle(.set(config(skip: true, control: false))).ok)
        XCTAssertFalse(h.gaugeCheck.storedValue, "charge control off: macOS manages charging its own way")
        XCTAssertTrue(engine.handle(.set(config(skip: true, limit: 100))).ok)
        XCTAssertFalse(h.gaugeCheck.storedValue, "no limit, nothing to protect")
    }

    func testASettingChargeGuardNeverMadeIsLeftAlone() {
        h.gaugeCheck.storedValue = true
        h.start()
        XCTAssertEqual(h.gaugeCheck.writes, [])
    }

    func testTheRestartNoteSurvivesAHelperRestart() {
        h.start(config: config(skip: true))
        let again = h.start(config: config(skip: true))
        XCTAssertEqual(again.status.fullChargeSkip?.needsRestart, true)
        XCTAssertEqual(h.gaugeCheck.writes, [true])
    }

    func testAFailureIsReported() {
        h.gaugeCheck.error = FakeError(message: "read-only volume")
        let engine = h.start(config: config(skip: true))
        XCTAssertTrue(engine.status.fullChargeSkip?.problem?.contains("read-only volume") ?? false,
                      engine.status.fullChargeSkip?.problem ?? "nil")
        h.gaugeCheck.error = nil
        engine.evaluate(.timer)
        XCTAssertNil(engine.status.fullChargeSkip?.problem)
        XCTAssertTrue(h.gaugeCheck.storedValue)
    }

    func testADryRunWritesNothing() {
        h.start(config: config(skip: true), dryRun: true)
        XCTAssertEqual(h.gaugeCheck.writes, [])
        XCTAssertTrue(h.logs.contains("[dry-run] would store"))
    }
}
