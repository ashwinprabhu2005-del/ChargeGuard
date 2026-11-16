import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// Bypass: on firmware without a charging-inhibit key the limit can also be held by macOS's
/// own Charge Limit, which keeps the Mac on the adapter while the battery rests. ChargeGuard
/// then leaves the adapter alone at the limit, and falls back to cutting it when the battery
/// keeps charging past the limit.
final class BypassModeTests: XCTestCase {

    private func harness(limit: Int = 80, percent: Int, pluggedIn: Bool = true, bypass: Bool = true,
                         capabilities: HardwareCapabilities = .adapterMode,
                         configure: (inout ChargeConfig) -> Void = { _ in }) -> Harness {
        Harness(limit: limit, percent: percent, pluggedIn: pluggedIn, capabilities: capabilities) {
            $0.bypassMode = bypass
            configure(&$0)
        }
    }

    // MARK: Hold

    func testBelowTheLimitChargesNormally() {
        var h = harness(percent: 60)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .charging)
        assertHardware(d, charging: true, adapter: true)
    }

    func testAtTheLimitTheAdapterStaysOn() {
        var h = harness(percent: 80)
        h.isChargingOverride = false          // macOS has stopped the charge
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: true, adapter: true)
        XCTAssertTrue(d.message.contains("adapter power"), d.message)
        XCTAssertFalse(h.state.nativeHoldFailed)
    }

    func testTheAdapterIsNeverCutWhileMacOSHolds() {
        var h = harness(percent: 80)
        h.isChargingOverride = false
        for percent in [80, 81, 80, 80, 79, 80, 81] {
            h.percent = percent
            let d = h.advance(60)
            XCTAssertTrue(d.adapterEnabled, "at \(percent)%")
            XCTAssertEqual(d.mode == .limitReached, percent >= 80, "at \(percent)%: \(d.mode)")
        }
    }

    /// macOS's Settings only offers 80–95%, but the helper can set any limit below 100%.
    func testAnyLimitBelow100CanBeHeldByMacOS() {
        for limit in [20, 50, 60, 79, 80, 85, 90, 95, 99] {
            var h = harness(limit: limit, percent: limit)
            h.isChargingOverride = false
            let d = h.evaluate()
            XCTAssertEqual(d.mode, .limitReached, "\(limit)%")
            assertHardware(d, charging: true, adapter: true)
        }
    }

    func testAboveALowerLimitTheStatusSaysMacOSIsBringingTheBatteryDown() {
        var h = harness(limit: 60, percent: 80)
        h.isChargingOverride = false
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: true, adapter: true)
        XCTAssertTrue(d.message.contains("Lowering to 60%"), d.message)
        XCTAssertTrue(d.message.contains("now 80%"), d.message)
        h.percent = 61
        XCTAssertTrue(h.advance(60).message.contains("battery resting"), "one point above is a normal hold")
    }

    func testHoldingAtALowLimitNeverCutsTheAdapter() {
        var h = harness(limit: 50, percent: 50)
        h.isChargingOverride = false
        for percent in [50, 51, 50, 49, 50] {
            h.percent = percent
            XCTAssertTrue(h.advance(60).adapterEnabled, "at \(percent)%")
        }
    }

    func testALowLimitFallsBackToCuttingTheAdapterWhenTheBatteryKeepsCharging() {
        var h = harness(limit: 50, percent: 52)
        h.isChargingOverride = true
        let d = h.evaluate()
        XCTAssertTrue(h.state.nativeHoldFailed)
        assertHardware(d, charging: false, adapter: false)
    }

    func testLedShowsTheHold() {
        var h = harness(percent: 80) { $0.ledMode = .chargeAware; $0.ledIndicateChargeLimit = true }
        h.isChargingOverride = false
        XCTAssertEqual(h.evaluate().led, .green)
    }

    // MARK: Where bypass does not apply

    func testBypassOffCutsTheAdapterAtTheLimit() {
        var h = harness(percent: 80, bypass: false)
        h.isChargingOverride = false
        assertHardware(h.evaluate(), charging: false, adapter: false)
    }

    /// No limit (100%) means nothing to hold.
    func testNoLimitIsPlainCharging() {
        var h = harness(limit: 100, percent: 95)
        let d = h.evaluate()
        XCTAssertNotEqual(d.mode, .limitReached)
        assertHardware(d, charging: true, adapter: true)
    }

    func testBypassNeedsChargeControlOn() {
        var h = harness(percent: 85) { $0.controlEnabled = false }
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .disabled)
        assertHardware(d, charging: true, adapter: true)
    }

    /// With a charging key the limit already holds the battery with the adapter on.
    func testBypassChangesNothingWithAChargingKey() {
        var h = harness(percent: 85, capabilities: .full)
        assertHardware(h.evaluate(), charging: false, adapter: true)
    }

    func testSailingAndTheHardwarePercentageAreIgnored() {
        var h = harness(percent: 80) { $0.sailingMode = true; $0.sailingRange = 8; $0.useHardwarePercentage = true }
        h.hardwareOffset = -4                  // hardware gauge reads 76
        h.isChargingOverride = false
        XCTAssertEqual(h.evaluate().mode, .limitReached, "decides by the percentage macOS shows")
        h.percent = 78
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .charging, "no sailing band: macOS decides when charging resumes")
        assertHardware(d, charging: true, adapter: true)
    }

    // MARK: Other holds still use the adapter

    func testHeatProtectionStillCutsTheAdapter() {
        var h = harness(percent: 60) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.temperature = 38
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .heatProtection)
        assertHardware(d, charging: false, adapter: false)
    }

    /// At the limit macOS isn't charging, so a hot battery has nothing to pause; cutting the adapter
    /// would only run the Mac on the battery.
    func testHeatProtectionLeavesTheAdapterOnWhileTheBatteryRestsAtTheLimit() {
        var h = harness(limit: 60, percent: 60) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.isChargingOverride = false
        for temperature in [30.0, 36, 41, 36, 34, 30] {
            h.temperature = temperature
            let d = h.advance(60)
            XCTAssertEqual(d.mode, .limitReached, "at \(temperature) °C")
            assertHardware(d, charging: true, adapter: true)
        }
        XCTAssertFalse(h.state.heatHold)
    }

    func testHeatProtectionStillPausesChargingJustBelowTheLimit() {
        var h = harness(limit: 60, percent: 59) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.temperature = 38
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .heatProtection)
        assertHardware(d, charging: false, adapter: false)
    }

    func testHeatProtectionStillAppliesAtTheLimitOnceTheFallbackTookOver() {
        var h = harness(limit: 60, percent: 60) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.state.nativeHoldFailed = true
        h.temperature = 38
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .heatProtection)
        assertHardware(d, charging: false, adapter: false)
    }

    /// Without Bypass the hold at the limit cuts the adapter anyway; heat protection changes nothing there.
    func testWithoutBypassHeatProtectionKeepsItsOwnMode() {
        var h = harness(limit: 60, percent: 60, bypass: false) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.temperature = 38
        XCTAssertEqual(h.evaluate().mode, .heatProtection)
    }

    func testPauseStillCutsTheAdapter() {
        var h = harness(percent: 60)
        XCTAssertTrue(h.command(.pauseCharging, value: 30).ok)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .paused)
        XCTAssertFalse(d.adapterEnabled)
    }

    func testDischargeStillCutsTheAdapter() {
        var h = harness(percent: 95)
        XCTAssertTrue(h.command(.startDischarge).ok)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertFalse(d.adapterEnabled)
    }

    func testOnBatteryNothingIsCut() {
        var h = harness(percent: 90, pluggedIn: false)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .onBattery)
        XCTAssertTrue(d.adapterEnabled)
    }

    func testSleepKeepsTheAdapterOn() {
        var h = harness(percent: 85)
        h.isChargingOverride = false
        XCTAssertTrue(h.evaluate().adapterEnabled)
        XCTAssertTrue(h.sleep().adapterEnabled, "macOS keeps holding the limit while the Mac sleeps")
    }

    // MARK: Safety net

    func testAnOvershootOfOnePointIsTolerated() {
        var h = harness(percent: 81)
        h.isChargingOverride = true
        let d = h.evaluate()
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(h.state.nativeHoldFailed)
    }

    func testChargingTwoPointsPastTheLimitFallsBackToCuttingTheAdapter() {
        var h = harness(percent: 82)
        h.isChargingOverride = true
        let d = h.evaluate()
        XCTAssertTrue(h.state.nativeHoldFailed)
        assertHardware(d, charging: false, adapter: false)
        // From here on the hold is the adapter-mode band: cut at the limit, resume 4+ lower.
        h.isChargingOverride = nil
        h.percent = 80
        XCTAssertFalse(h.advance(60).adapterEnabled)
    }

    func testBeingAboveTheLimitWithoutChargingIsNotAFailure() {
        var h = harness(percent: 90)
        h.isChargingOverride = false          // e.g. the battery was above the limit before it was set
        assertHardware(h.evaluate(), charging: true, adapter: true)
        XCTAssertFalse(h.state.nativeHoldFailed)
    }

    func testMacOSGetsAnotherChanceOnceTheBatteryIsOneBandBelowTheLimit() {
        var h = harness(percent: 83)
        h.isChargingOverride = true
        h.evaluate()
        XCTAssertTrue(h.state.nativeHoldFailed)

        h.isChargingOverride = nil
        h.percent = 75
        h.advance(60)
        h.percent = 75
        let resumed = h.advance(60)
        XCTAssertFalse(h.state.nativeHoldFailed)
        assertHardware(resumed, charging: true, adapter: true)
        XCTAssertEqual(resumed.mode, .charging)
    }

    func testReplugEndsTheFallback() {
        var h = harness(percent: 83)
        h.isChargingOverride = true
        h.evaluate()
        XCTAssertTrue(h.state.nativeHoldFailed)

        h.isChargingOverride = nil
        h.adapterInputDisabledReading = false     // the live SMC value makes the plug signal trustworthy
        h.pluggedIn = false
        h.advance(60)
        h.pluggedIn = true
        h.advance(60)
        XCTAssertFalse(h.state.nativeHoldFailed)
    }

    func testTurningBypassOffEndsTheFallback() {
        var h = harness(percent: 83)
        h.isChargingOverride = true
        h.evaluate()
        XCTAssertTrue(h.state.nativeHoldFailed)
        h.config.bypassMode = false
        h.isChargingOverride = nil
        assertHardware(h.advance(60), charging: false, adapter: false)
        XCTAssertFalse(h.state.nativeHoldFailed)
    }

    // MARK: macOS's own limit

    /// The app sets macOS's Charge Limit to ChargeGuard's limit: that is not someone else's cap.
    func testItsOwnSystemLimitDoesNotBlockTopUp() {
        var h = harness(percent: 80)
        h.systemChargeLimit = 80
        let result = h.command(.startTopUp)
        XCTAssertTrue(result.ok, result.message ?? "")
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .topUp)
        XCTAssertEqual(d.message, StatusText.toppingUp)
        assertHardware(d, charging: true, adapter: true)
    }

    func testItsOwnSystemLimitDoesNotBlockCalibration() {
        var h = harness(percent: 80)
        h.systemChargeLimit = 80
        XCTAssertTrue(h.command(.startCalibration).ok)
    }

    func testAnotherSystemLimitStillBlocksTopUp() {
        var h = harness(percent: 70)
        h.systemChargeLimit = 90               // set by the user, not ChargeGuard's 80
        XCTAssertFalse(h.command(.startTopUp).ok)
    }

    func testWithoutBypassTheSystemLimitStillBlocksTopUp() {
        var h = harness(percent: 70, bypass: false)
        h.systemChargeLimit = 80
        XCTAssertFalse(h.command(.startTopUp).ok)
    }

    // MARK: Persistence

    func testTheFallbackFlagSurvivesARestart() throws {
        var state = ControllerState()
        state.nativeHoldFailed = true
        let decoded = try JSONDecoder().decode(ControllerState.self, from: JSONEncoder().encode(state))
        XCTAssertTrue(decoded.nativeHoldFailed)
        let old = try JSONDecoder().decode(ControllerState.self, from: Data("{}".utf8))
        XCTAssertFalse(old.nativeHoldFailed, "state files from before bypass still load")
    }
}
