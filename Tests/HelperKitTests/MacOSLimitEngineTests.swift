import XCTest
import BatteryKit
import ChargeCore
import ChargeGuardShared
@testable import HelperKit

/// Bypass in the helper: it sets macOS's own Charge Limit to ChargeGuard's limit, checks that
/// macOS enforces it, lifts it for Top Up, and gives the user's own setting back.
final class MacOSLimitEngineTests: XCTestCase {
    private var h: EngineHarness!

    private static let adapterOnly = HardwareCapabilities(chargingScheme: .adapterOnly, adapterScheme: .chie,
                                                          hasMagSafeLED: true, isAppleSilicon: true, canWrite: true,
                                                          modelIdentifier: "Mac17,2")

    override func setUpWithError() throws {
        h = try EngineHarness(capabilities: Self.adapterOnly)
    }

    override func tearDown() {
        h.tearDown()
    }

    private func bypassConfig(limit: Int = 60) -> ChargeConfig {
        var config = ChargeConfig()
        config.chargeLimit = limit
        config.bypassMode = true
        return config
    }

    func testBypassSetsMacOSsLimitAndTheStatusReportsIt() {
        let engine = h.start(config: bypassConfig(limit: 60))
        XCTAssertEqual(h.macOSLimit.storedLimit, 60)
        XCTAssertEqual(h.macOSLimit.storedFeature, 1)
        XCTAssertEqual(engine.status.macOSLimit?.wanted, 60)
        XCTAssertEqual(engine.status.macOSLimit?.supported, true)
        XCTAssertEqual(engine.status.macOSLimit?.verified, false, "macOS has not been seen to enforce it yet")

        h.clock.advance(by: 10)
        engine.evaluate(.timer)
        XCTAssertEqual(engine.status.macOSLimit?.verified, true)
        XCTAssertEqual(engine.status.macOSLimit?.active, [60, 60])
        XCTAssertEqual(engine.status.macOSLimit?.managed, true)
        XCTAssertNil(engine.status.lastError)
    }

    func testMacsWithAChargingKeyAreLeftAlone() throws {
        h = try EngineHarness()        // CHTE + CHIE
        let engine = h.start(config: bypassConfig())
        XCTAssertTrue(h.macOSLimit.writes.isEmpty)
        XCTAssertNil(engine.status.macOSLimit?.wanted)
    }

    func testBypassOffAtStartLeavesMacOSAlone() {
        var config = bypassConfig()
        config.bypassMode = false
        h.start(config: config)
        XCTAssertTrue(h.macOSLimit.writes.isEmpty)
        XCTAssertEqual(h.macOSLimit.reloads, 0)
    }

    func testTurningBypassOffPutsTheUsersOwnLimitBack() {
        h.macOSLimit.storedLimit = 90
        let engine = h.start(config: bypassConfig(limit: 60))
        XCTAssertEqual(h.macOSLimit.storedLimit, 60)

        var off = bypassConfig(limit: 60)
        off.bypassMode = false
        XCTAssertTrue(engine.handle(.set(off)).ok)
        XCTAssertEqual(h.macOSLimit.storedLimit, 90)
        XCTAssertEqual(engine.status.macOSLimit?.managed, false)
    }

    func testChangingTheLimitMovesMacOSsLimit() {
        let engine = h.start(config: bypassConfig(limit: 60))
        XCTAssertTrue(engine.handle(.run(.setLimit, value: 50)).ok)
        XCTAssertEqual(h.macOSLimit.storedLimit, 50)
    }

    func testTopUpLiftsTheLimitAndItReturnsWhenTheTopUpEnds() {
        let engine = h.start(config: bypassConfig(limit: 60), policy: StandardChargePolicy())
        XCTAssertEqual(h.macOSLimit.storedLimit, 60)
        XCTAssertTrue(engine.handle(.run(.startTopUp)).ok)
        XCTAssertEqual(h.macOSLimit.storedLimit, 100)
        XCTAssertTrue(engine.handle(.run(.stopTopUp)).ok)
        XCTAssertEqual(h.macOSLimit.storedLimit, 60)
    }

    func testAMacOSThatIgnoresTheLimitIsReportedAndClears() {
        h.macOSLimit.reloadTakesEffect = false
        let engine = h.start(config: bypassConfig(limit: 60))
        // macOS may need minutes to apply a changed limit (it did on a 20 W charger): no error before that.
        for _ in 0..<8 {
            h.clock.advance(by: 60)
            engine.evaluate(.timer)
        }
        XCTAssertNil(engine.status.lastError, "\(String(describing: engine.status.lastError))")
        XCTAssertEqual(engine.status.macOSLimit?.verified, false)
        for _ in 0..<(Int(MacOSLimitManager.verifyTimeout / 60) - 6) {
            h.clock.advance(by: 60)
            engine.evaluate(.timer)
        }
        XCTAssertTrue(engine.status.lastError?.contains("hasn't applied the 60%") ?? false, "\(String(describing: engine.status.lastError))")
        XCTAssertNotNil(engine.status.macOSLimit?.problem)

        h.macOSLimit.reloadTakesEffect = true
        h.clock.advance(by: 400)
        engine.evaluate(.timer)             // retries the write
        h.clock.advance(by: 10)
        engine.evaluate(.timer)             // and sees macOS enforce it
        XCTAssertNil(engine.status.lastError)
        XCTAssertEqual(engine.status.macOSLimit?.verified, true)
    }

    /// ChargeGuard's own discharge (or pause, or heat protection) cuts the adapter input. macOS then sees
    /// no charger and drops its limit: not a failure, and nothing to repeat every few minutes.
    func testNoProblemWhileChargeGuardHasTheAdapterCut() {
        h.macOSLimit.reloadTakesEffect = false
        h.policy.decision.adapterEnabled = false
        let engine = h.start(config: bypassConfig(limit: 60))
        XCTAssertEqual(h.hardware.adapter, false, "the adapter is cut")
        let writes = h.macOSLimit.writes.count
        for _ in 0..<40 {
            h.clock.advance(by: 10)
            engine.evaluate(.timer)
        }
        XCTAssertNil(engine.status.lastError, "\(String(describing: engine.status.lastError))")
        XCTAssertEqual(engine.status.macOSLimit?.waitingForCharger, true)
        XCTAssertEqual(h.macOSLimit.storedLimit, 60)
        XCTAssertEqual(h.macOSLimit.writes.count, writes)

        // The adapter is back and macOS still ignores the limit: now it is a problem.
        h.policy.decision.adapterEnabled = true
        for _ in 0..<(Int(MacOSLimitManager.verifyTimeout / 60) + 2) {
            h.clock.advance(by: 60)
            engine.evaluate(.timer)
        }
        XCTAssertTrue(engine.status.lastError?.contains("hasn't applied") ?? false)
        XCTAssertEqual(engine.status.macOSLimit?.waitingForCharger, false)
    }

    func testAnUnpluggedMacIsNotAProblemEither() {
        h.macOSLimit.reloadTakesEffect = false
        h.battery.current = .preview(percent: 70, charging: false, plugged: false)
        let engine = h.start(config: bypassConfig(limit: 60))
        for _ in 0..<12 {
            h.clock.advance(by: 10)
            engine.evaluate(.timer)
        }
        XCTAssertNil(engine.status.lastError)
        XCTAssertEqual(engine.status.macOSLimit?.waitingForCharger, true)
    }

    func testResetToDefaultsGivesTheUsersLimitBack() {
        h.macOSLimit.storedLimit = 85
        let engine = h.start(config: bypassConfig(limit: 60))
        XCTAssertEqual(h.macOSLimit.storedLimit, 60)
        XCTAssertTrue(engine.handle(HelperRequest(kind: .resetDefaults)).ok)
        XCTAssertEqual(h.macOSLimit.storedLimit, 85)
    }

    /// macOS keeps enforcing the limit while the helper restarts or is updated; only an explicit
    /// reset or the uninstaller gives it back.
    func testStoppingTheHelperLeavesTheLimitInPlace() {
        let engine = h.start(config: bypassConfig(limit: 60))
        engine.shutdown(reason: "test")
        XCTAssertEqual(h.macOSLimit.storedLimit, 60)
    }

    func testASleepingMacIsNotTouched() {
        let engine = h.start(config: bypassConfig(limit: 60))
        let writes = h.macOSLimit.writes.count
        engine.systemWillSleep()
        var changed = bypassConfig(limit: 50)
        changed.bypassMode = true
        _ = engine.handle(.set(changed))
        XCTAssertEqual(h.macOSLimit.writes.count, writes, "nothing is changed while the Mac sleeps")
    }

    func testDryRunNeverWrites() {
        let engine = h.start(config: bypassConfig(limit: 60), dryRun: true)
        XCTAssertTrue(h.macOSLimit.writes.isEmpty)
        XCTAssertEqual(h.macOSLimit.reloads, 0)
        XCTAssertNil(engine.status.lastError)
    }

    func testTheUsersLimitSurvivesAHelperRestart() throws {
        h.macOSLimit.storedLimit = 90
        let first = h.start(config: bypassConfig(limit: 60))
        first.shutdown(reason: "update")

        let second = h.start(config: bypassConfig(limit: 60))      // the same support directory
        XCTAssertEqual(second.status.macOSLimit?.originalLimit, 90)
        var off = bypassConfig(limit: 60)
        off.bypassMode = false
        XCTAssertTrue(second.handle(.set(off)).ok)
        XCTAssertEqual(h.macOSLimit.storedLimit, 90)
    }
}
