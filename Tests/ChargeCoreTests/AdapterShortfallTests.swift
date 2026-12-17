import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// A charger that can't power the Mac by itself (a small adapter under load, a hub port, a poor
/// cable): the battery supplies although it is plugged in. ChargeGuard says so after it lasts,
/// stops keeping the Mac awake for a charge that can't happen, and changes nothing in hardware.
final class AdapterShortfallTests: XCTestCase {

    private func harness(limit: Int = 55, percent: Int = 55, capabilities: HardwareCapabilities = .adapterMode,
                         bypass: Bool = true, configure: (inout ChargeConfig) -> Void = { _ in }) -> Harness {
        var h = Harness(limit: limit, percent: percent, capabilities: capabilities) {
            $0.bypassMode = bypass
            configure(&$0)
        }
        h.isChargingOverride = false
        h.adapterWatts = 20
        return h
    }

    /// The battery supplies `watts` on top of what the charger delivers.
    private func supply(_ h: inout Harness, watts: Double = 12, fromCharger: Double = 18) {
        h.batteryPowerW = -watts
        h.adapterPowerInW = fromCharger
    }

    private func rest(_ h: inout Harness) {
        h.batteryPowerW = 0
        h.adapterPowerInW = 15
    }

    /// Evaluates every 10 s, as the helper does.
    @discardableResult
    private func run(_ h: inout Harness, seconds: Int) -> ControlDecision {
        var d = h.evaluate()
        for _ in 0..<(seconds / 10) { d = h.advance(10) }
        return d
    }

    func testAShortLoadPeakChangesNothing() {
        var h = harness()
        rest(&h)
        XCTAssertEqual(h.evaluate().mode, .limitReached)
        supply(&h)
        XCTAssertEqual(run(&h, seconds: 100).mode, .limitReached)
        rest(&h)
        XCTAssertEqual(h.advance(10).mode, .limitReached)
        XCTAssertNil(h.state.adapterShortfall, "nothing left to time")
    }

    func testAWeakAdapterIsNamedAfterTwoMinutesAndTheHardwareIsLeftAlone() {
        var h = harness()
        supply(&h)
        let d = run(&h, seconds: 130)
        XCTAssertEqual(d.mode, .weakAdapter)
        XCTAssertEqual(d.message, StatusText.adapterCannotKeepUp(watts: 20, now: 55))
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(d.preventIdleSleep)
    }

    func testAChargerThatDeliversNothingIsSaidSo() {
        var h = harness(percent: 50)
        supply(&h, watts: 9, fromCharger: 0)
        let d = run(&h, seconds: 130)
        XCTAssertEqual(d.mode, .weakAdapter)
        XCTAssertEqual(d.message, StatusText.adapterNotSupplying(now: 50))

        // The same when the adapter input reads off although ChargeGuard left it on.
        var cut = harness(percent: 50)
        supply(&cut, watts: 9, fromCharger: 5)
        cut.adapterInputDisabledReading = true
        XCTAssertEqual(run(&cut, seconds: 130).message, StatusText.adapterNotSupplying(now: 50))
    }

    /// Below the limit with a charger too weak to charge: not "resting", not "charging", and the
    /// Mac may sleep (asleep, the same charger can charge it).
    func testBelowTheLimitTheMacIsNotKeptAwakeForAChargeThatCantHappen() {
        var h = harness(percent: 40) { $0.sleepBehavior = .preventSleepUntilLimit }
        supply(&h)
        XCTAssertTrue(h.evaluate().preventIdleSleep, "at first it may still start charging")
        let d = run(&h, seconds: 300)
        XCTAssertEqual(d.mode, .weakAdapter)
        XCTAssertFalse(d.preventIdleSleep)
        XCTAssertNil(h.state.notChargingSince, "a battery that supplies isn't resting")
    }

    func testItEndsOnlyOnceTheChargerCoversTheMacForAMinute() {
        var h = harness()
        supply(&h)
        XCTAssertEqual(run(&h, seconds: 130).mode, .weakAdapter)
        rest(&h)
        XCTAssertEqual(h.advance(10).mode, .weakAdapter, "one quiet moment is not enough")
        supply(&h)
        XCTAssertEqual(h.advance(10).mode, .weakAdapter, "and the next peak is still the same spell")
        rest(&h)
        XCTAssertEqual(run(&h, seconds: 50).mode, .weakAdapter)
        let d = h.advance(20)
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertNil(h.state.adapterShortfall)
    }

    func testUnpluggingStartsOver() {
        var h = harness()
        supply(&h)
        XCTAssertEqual(run(&h, seconds: 130).mode, .weakAdapter)
        h.pluggedIn = false
        XCTAssertEqual(h.advance(10).mode, .onBattery)
        XCTAssertNil(h.state.adapterShortfall)
        h.pluggedIn = true                       // another charger
        rest(&h)
        XCTAssertEqual(h.advance(10).mode, .limitReached)
    }

    func testSleepBetweenTwoEvaluationsDoesNotCountAsSupplying() {
        var h = harness()
        supply(&h)
        h.evaluate()
        XCTAssertEqual(h.advance(8 * 3600).mode, .limitReached)
        XCTAssertEqual(run(&h, seconds: 130).mode, .weakAdapter)
    }

    func testTheSavedStateIsNotRewrittenAtEveryEvaluation() {
        var h = harness()
        supply(&h)
        h.evaluate()
        h.advance(10)
        let saved = h.state.adapterShortfall
        h.advance(10)
        XCTAssertEqual(h.state.adapterShortfall, saved)
        h.advance(60)
        XCTAssertNotEqual(h.state.adapterShortfall, saved, "refreshed about once a minute")
    }

    func testMacOSsFullChargeWithAWeakAdapterIsShownAsSuch() {
        var h = harness(percent: 80)
        h.macOSChargingToFull = true
        supply(&h)
        XCTAssertEqual(run(&h, seconds: 130).mode, .weakAdapter)
    }

    func testMacOSRunningOnTheBatteryDuringItsFullChargeIsNotTheChargersFault() {
        var h = harness(percent: 100)
        h.macOSChargingToFull = true
        supply(&h, watts: 8, fromCharger: 0)
        let d = run(&h, seconds: 300)
        XCTAssertNotEqual(d.mode, .weakAdapter)
        XCTAssertEqual(d.message, StatusText.macOSRecalibratingAtFull(limit: 55))
    }

    func testAHoldWithAChargingKeyIsStillDebouncedAfterAWeakSpell() {
        var h = harness(limit: 80, percent: 80, capabilities: .full, bypass: false)
        supply(&h)
        XCTAssertEqual(run(&h, seconds: 130).mode, .weakAdapter)
        h.state.lastChargingToggleAt = h.now      // charging was just stopped at the limit
        h.percent = 79
        rest(&h)
        XCTAssertEqual(h.advance(10).chargingEnabled, false, "a 1% dip doesn't restart charging at once")
    }

    func testChargeGuardsOwnDischargeAndPauseAreNotAWeakAdapter() {
        var discharge = harness(percent: 90)
        XCTAssertTrue(discharge.command(.startDischarge).ok)
        supply(&discharge, watts: 20, fromCharger: 0)
        XCTAssertEqual(run(&discharge, seconds: 300).mode, .discharging)
        XCTAssertNil(discharge.state.adapterShortfall)

        var paused = harness(percent: 50)
        XCTAssertTrue(paused.command(.pauseCharging, value: 60).ok)
        supply(&paused, watts: 20, fromCharger: 0)
        XCTAssertEqual(run(&paused, seconds: 300).mode, .paused)
    }

    /// Bypass off (the limit held by cutting the adapter): running on the battery at the limit is
    /// the method, not the charger; below it, a weak charger is still named.
    func testAdapterModeOnlyBlamesTheChargerWhileItsInputIsOn() {
        var holding = harness(percent: 55, bypass: false)
        supply(&holding, watts: 10, fromCharger: 0)
        XCTAssertEqual(run(&holding, seconds: 300).mode, .limitReached)

        var charging = harness(percent: 40, bypass: false)
        supply(&charging)
        XCTAssertEqual(run(&charging, seconds: 130).mode, .weakAdapter)
    }

    func testAChargingKeyMacNamesAWeakAdapterAtItsLimit() {
        var h = harness(limit: 80, percent: 80, capabilities: .full, bypass: false)
        supply(&h)
        let d = run(&h, seconds: 130)
        XCTAssertEqual(d.mode, .weakAdapter)
        assertHardware(d, charging: false, adapter: true)
    }

    /// macOS brings the battery down by running the Mac on it, for hours: arriving at the limit
    /// must not leave a "weak adapter" behind.
    func testMacOSsWayDownToTheLimitIsNeverBlamedOnTheCharger() {
        var h = harness(percent: 58)
        supply(&h, watts: 9, fromCharger: 0)
        for percent in [58, 57, 56] {
            h.percent = percent
            XCTAssertEqual(run(&h, seconds: 300).mode, .lowering, "at \(percent)%")
            XCTAssertNil(h.state.adapterShortfall, "at \(percent)%")
        }
        h.percent = 55
        rest(&h)
        XCTAssertEqual(h.advance(10).mode, .limitReached)
    }

    func testAWeakAdapterOnePointAboveTheLimitIsStillNamed() {
        var h = harness(percent: 56)
        supply(&h)
        XCTAssertEqual(run(&h, seconds: 130).mode, .weakAdapter)
    }

    func testUnknownPowerFlowClaimsNothing() {
        var h = harness(percent: 40)
        XCTAssertEqual(run(&h, seconds: 300).mode, .resting)
        XCTAssertNil(h.state.adapterShortfall)
    }

    func testOlderSavedStateStillLoads() throws {
        let old = Data(#"{"topUpActive":false,"wasPluggedIn":true,"lastMode":"resting"}"#.utf8)
        let state = try JSONDecoder().decode(ControllerState.self, from: old)
        XCTAssertNil(state.adapterShortfall)
        XCTAssertEqual(state.lastMode, .resting)
    }
}
