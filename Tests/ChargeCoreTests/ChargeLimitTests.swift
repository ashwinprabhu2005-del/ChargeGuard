import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// Rules 9 and 10: the limit itself and limit = 100%.
final class ChargeLimitTests: XCTestCase {
    func testChargesBelowTheLimit() {
        var h = Harness(percent: 50)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.message, "Charging to 80%")
        assertHardware(d, charging: true, adapter: true)
        XCTAssertTrue(d.events.isEmpty)
    }

    func testHoldsAtTheLimit() {
        var h = Harness(percent: 80)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertEqual(d.message, "Charge limit reached (80%)")
        assertHardware(d, charging: false, adapter: true)
    }

    func testHoldsAboveTheLimitWithoutAutomaticDischarge() {
        var h = Harness(percent: 97)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: false, adapter: true)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testLimitReachedIsReportedOnlyOnTheTransition() {
        var h = Harness(percent: 79)
        h.evaluate()
        h.percent = 80
        XCTAssertEqual(h.advance(60).events, [.limitReached(80)])
        XCTAssertEqual(h.advance(60).events, [])
        h.percent = 81
        XCTAssertEqual(h.advance(600).events, [])
    }

    func testPluggingInAboveTheLimitHoldsAndReportsOnce() {
        var h = Harness(percent: 90, pluggedIn: false)
        XCTAssertEqual(h.evaluate().mode, .onBattery)
        h.pluggedIn = true
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: false, adapter: true)
        XCTAssertEqual(d.events, [.limitReached(80)])
        XCTAssertEqual(h.advance(60).events, [])
    }

    func testChangingTheLimitWhileHoldingReportsTheNewLimit() {
        var h = Harness(percent: 85)
        XCTAssertEqual(h.evaluate().events, [.limitReached(80)])
        h.config.chargeLimit = 70
        let d = h.advance(10)
        XCTAssertEqual(d.events, [.limitReached(70)])
        XCTAssertEqual(d.message, "Charge limit reached (70%)")
    }

    func testRaisingTheLimitResumesCharging() {
        var h = Harness(percent: 80)
        h.evaluate()
        XCTAssertTrue(h.command(.setLimit, value: 90).ok)
        let d = h.advance(1)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.message, "Charging to 90%")
        XCTAssertEqual(d.events, [.chargingResumed(80)])
    }

    func testSimulatedChargeStopsExactlyAtTheLimit() {
        var h = Harness(percent: 60)
        h.evaluate()
        let decisions = h.simulate(minutes: 180)
        XCTAssertEqual(h.percent, 80)
        XCTAssertEqual(h.lastDecision?.mode, .limitReached)
        XCTAssertEqual(decisions.flatMap(\.events), [.limitReached(80)])
    }

    func testLimit100ChargesUntilFull() {
        var h = Harness(limit: 100, percent: 95)
        let charging = h.evaluate()
        XCTAssertEqual(charging.mode, .charging)
        XCTAssertEqual(charging.message, "Charging to 100%")

        h.percent = 100
        let full = h.advance(60)
        XCTAssertEqual(full.mode, .full)
        XCTAssertEqual(full.message, "Fully charged")
        assertHardware(full, charging: true, adapter: true)
    }

    func testLimit100NeverSailsOrDischarges() {
        var h = Harness(limit: 100, percent: 100) {
            $0.automaticDischarge = true
            $0.sailingMode = true
        }
        h.state.sailingHold = true
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .full)
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(h.state.sailingHold)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testLimit100ReportsChargingWhenNotYetFull() {
        var h = Harness(limit: 100, percent: 99)
        h.fullyChargedOverride = false
        XCTAssertEqual(h.evaluate().mode, .charging)
    }
}

/// The anti-flapping debounce around the limit.
final class ChargingDebounceTests: XCTestCase {
    /// Charges at 79%, reaches the limit 60 s later (charging turned off at that moment).
    private func harnessHoldingAtLimit(_ configure: (inout ChargeConfig) -> Void = { _ in }) -> Harness {
        var h = Harness(percent: 79, configure: configure)
        h.evaluate()
        h.percent = 80
        XCTAssertEqual(h.advance(60).mode, .limitReached)
        return h
    }

    func testNoiseJustBelowTheLimitDoesNotRestartChargingWithinTheDebounce() {
        var h = harnessHoldingAtLimit()
        h.percent = 79
        let d = h.advance(20)
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertEqual(d.message, "Charge limit reached (80%)")
        XCTAssertFalse(d.chargingEnabled)
        XCTAssertEqual(h.advance(39).mode, .limitReached)
    }

    func testChargingResumesOnceTheDebounceHasElapsed() {
        var h = harnessHoldingAtLimit()
        h.percent = 79
        h.advance(20)
        let d = h.advance(40)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertTrue(d.chargingEnabled)
        XCTAssertEqual(d.events, [.chargingResumed(79)])
    }

    func testDebounceNeverDelaysTurningChargingOff() {
        var h = harnessHoldingAtLimit()
        h.percent = 79
        XCTAssertEqual(h.advance(60).mode, .charging) // charging toggled back on just now
        h.percent = 80
        let d = h.advance(1)
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertFalse(d.chargingEnabled)
    }

    func testSetLimitCommandBypassesTheDebounce() {
        var h = harnessHoldingAtLimit()
        h.percent = 79
        h.advance(10)
        XCTAssertTrue(h.command(.setLimit, value: 80).ok)
        XCTAssertNil(h.state.lastChargingToggleAt)
        XCTAssertEqual(h.advance(1).mode, .charging)
    }

    func testTopUpBypassesTheDebounce() {
        var h = harnessHoldingAtLimit()
        h.percent = 79
        h.advance(10)
        XCTAssertTrue(h.command(.startTopUp).ok)
        let d = h.advance(1)
        XCTAssertEqual(d.mode, .topUp)
        XCTAssertTrue(d.chargingEnabled)
    }

    func testEnableControlBypassesTheDebounce() {
        var h = harnessHoldingAtLimit()
        h.percent = 79
        h.advance(10)
        XCTAssertTrue(h.command(.enableControl).ok)
        XCTAssertEqual(h.advance(1).mode, .charging)
    }

    func testLimitChangedThroughConfigIsNotDebounced() {
        var h = harnessHoldingAtLimit()
        h.config.chargeLimit = 90
        let d = h.advance(5)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.message, "Charging to 90%")
    }

    func testToggleTimestampInTheFutureDoesNotBlock() {
        var h = harnessHoldingAtLimit()
        h.state.lastChargingToggleAt = h.now.addingTimeInterval(3600) // clock moved backwards
        h.percent = 79
        XCTAssertEqual(h.advance(5).mode, .charging)
    }

    func testDebounceDoesNotApplyAfterHeatProtection() {
        var h = Harness(percent: 70) { $0.heatProtection = true }
        h.temperature = 40
        XCTAssertEqual(h.evaluate().mode, .heatProtection)
        h.temperature = 30
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.events, [.heatProtectionEnded(30)])
    }

    func testToggleTimeIsRecordedOnlyWhenChargingChanges() {
        var h = Harness(percent: 50)
        h.evaluate()
        let first = h.state.lastChargingToggleAt
        XCTAssertEqual(first, h.now, "first decision differs from the unknown applied value")
        h.advance(60)
        XCTAssertEqual(h.state.lastChargingToggleAt, first)
        h.percent = 80
        h.advance(60)
        XCTAssertEqual(h.state.lastChargingToggleAt, h.now)
    }

    func testFailedHardwareWriteNeverTriggersTheDebounce() {
        var h = harnessHoldingAtLimit()
        h.helperApplies = false
        h.state.appliedChargingEnabled = true // the write to inhibit charging never happened
        h.percent = 79
        XCTAssertEqual(h.advance(5).mode, .charging)
    }
}
