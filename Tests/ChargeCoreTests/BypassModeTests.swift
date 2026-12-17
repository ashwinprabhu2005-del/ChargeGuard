import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// Bypass: on firmware without a charging-inhibit key the limit can also be held by macOS's
/// own Charge Limit, which keeps the Mac on the adapter while the battery rests. ChargeGuard
/// then never switches the Mac to battery power by itself: not at the limit, not when macOS
/// charges past it (its gauge recalibration), not for heat or automatic discharge.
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
        XCTAssertEqual(d.mode, .lowering)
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

    func testChargingPastALowLimitNeverCutsTheAdapter() {
        var h = harness(limit: 50, percent: 52)
        h.isChargingOverride = true
        let d = h.evaluate()
        assertHardware(d, charging: true, adapter: true)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.message, StatusText.bypassNotHeld(limit: 50, now: 52))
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

    // MARK: Heat protection under Bypass

    /// Pausing a charge would cut the adapter and run the Mac on the battery, which Bypass never
    /// does by itself; macOS manages the charging temperature.
    func testHeatProtectionNeverCutsTheAdapterUnderBypass() {
        var h = harness(limit: 60, percent: 59) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        for temperature in [30.0, 36, 41, 45, 36, 30] {
            h.temperature = temperature
            let d = h.advance(60)
            XCTAssertEqual(d.mode, .charging, "at \(temperature) °C")
            assertHardware(d, charging: true, adapter: true)
        }
        XCTAssertFalse(h.state.heatHold)
        XCTAssertFalse(h.events.contains { if case .heatProtectionStarted = $0 { return true } else { return false } })
    }

    func testAHotTopUpUnderBypassKeepsTheAdapterOn() {
        var h = harness(limit: 60, percent: 70) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        XCTAssertTrue(h.command(.startTopUp).ok)
        h.temperature = 40
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .topUp)
        assertHardware(d, charging: true, adapter: true)
    }

    /// The user starts calibration (it runs on battery for hours anyway), so its heat pause stays.
    func testCalibrationKeepsItsHeatPauseUnderBypass() {
        var h = harness(limit: 60, percent: 70) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        XCTAssertTrue(h.command(.startCalibration).ok)
        h.temperature = 40
        XCTAssertEqual(h.evaluate().mode, .heatProtection)
    }

    /// A heat hold left from before Bypass (or from an older helper) is dropped at once.
    func testAnOldHeatHoldIsDroppedUnderBypass() {
        var h = harness(limit: 60, percent: 55) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.state.heatHold = true
        h.temperature = 34
        let d = h.evaluate()
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(h.state.heatHold)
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

    // MARK: Charging past the limit

    func testAnOvershootOfOnePointIsAHold() {
        var h = harness(percent: 81)
        h.isChargingOverride = true
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: true, adapter: true)
    }

    func testChargingPastTheLimitIsReportedAndNeverInterrupted() {
        var h = harness(percent: 82) { $0.automaticDischarge = true }
        h.isChargingOverride = true
        for percent in [82, 85, 90, 96, 99] {
            h.percent = percent
            let d = h.advance(120)
            XCTAssertEqual(d.mode, .charging, "at \(percent)%")
            XCTAssertEqual(d.message, StatusText.bypassNotHeld(limit: 80, now: percent))
            assertHardware(d, charging: true, adapter: true)
            XCTAssertFalse(d.preventIdleSleep)
        }
        XCTAssertFalse(h.events.contains(.limitReached(80)))
    }

    func testBeingAboveTheLimitWithoutChargingIsAHold() {
        var h = harness(percent: 90)
        h.isChargingOverride = false          // e.g. the battery was above the limit before it was set
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .lowering)
        XCTAssertEqual(d.message, StatusText.bypassLowering(limit: 80, now: 90))
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(d.events.contains(.limitReached(80)), "being lowered, not reached")
    }

    /// 2026-11-29: plugging in a 65 W adapter made macOS recalibrate its gauge (charge to full over
    /// the 55% limit). The old safety net took that for a failure, cut the adapter ("Sailing") and,
    /// each time it reconnected, macOS charged again: a loop of small charge cycles.
    func testMacOSsRecalibrationChargeIsLeftAlone() {
        var h = harness(limit: 55, percent: 52) {
            $0.automaticDischarge = true; $0.heatProtection = true; $0.maxTemperatureC = 35
        }
        h.isChargingOverride = false
        h.evaluate()
        h.advance(BypassRest.delay + 1)
        h.macOSChargingToFull = true
        h.isChargingOverride = true
        h.temperature = 36
        _ = h.takeEvents()
        for percent in [52, 54, 55, 57, 60, 75, 90, 99] {
            h.percent = percent
            let d = h.advance(120)
            XCTAssertEqual(d.mode, .charging, "at \(percent)%")
            XCTAssertEqual(d.message, StatusText.macOSChargingToFull(limit: 55))
            assertHardware(d, charging: true, adapter: true)
        }
        XCTAssertFalse(h.state.dischargeActive)
        XCTAssertFalse(h.state.sailingHold)
        XCTAssertTrue(h.takeEvents().isEmpty, "nothing was reached, discharged or paused")

        h.percent = 100
        h.isChargingOverride = false
        h.fullyChargedOverride = true
        let atFull = h.advance(120)
        XCTAssertEqual(atFull.mode, .full)
        XCTAssertEqual(atFull.message, StatusText.macOSRecalibratingAtFull(limit: 55))
        assertHardware(atFull, charging: true, adapter: true)

        h.macOSChargingToFull = false          // macOS is done and applies the limit again
        h.fullyChargedOverride = nil
        let after = h.advance(120)
        XCTAssertEqual(after.mode, .lowering)
        XCTAssertEqual(after.message, StatusText.bypassLowering(limit: 55, now: 100))
        assertHardware(after, charging: true, adapter: true)
        XCTAssertFalse(after.events.contains(.limitReached(55)))
    }

    func testARecalibrationBelowTheLimitStillKeepsTheMacAwakeUntilTheLimit() {
        var h = harness(limit: 55, percent: 50) { $0.sleepBehavior = .preventSleepUntilLimit }
        h.macOSChargingToFull = true
        XCTAssertTrue(h.evaluate().preventIdleSleep)
        h.percent = 56
        XCTAssertFalse(h.advance(60).preventIdleSleep, "past the limit there is nothing to wait for")
    }

    func testARecalibrationThatPausesIsNotResting() {
        var h = notChargingHarness(limit: 60, percent: 58)
        h.macOSChargingToFull = true
        let d = h.advance(BypassRest.delay + 1)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.message, StatusText.macOSChargingToFull(limit: 60))
        XCTAssertNil(h.state.notChargingSince)
    }

    func testWithoutBypassARecalibrationChangesNothing() {
        var h = harness(percent: 80, bypass: false)
        h.macOSChargingToFull = true
        assertHardware(h.evaluate(), charging: false, adapter: false)
    }

    // MARK: Lowering

    /// After macOS charged to full (or the limit was lowered) the status follows what happens:
    /// waiting for macOS, lowering while it runs the Mac on the battery, then the hold.
    func testTheWayDownFromAboveTheLimitHasItsOwnStatus() {
        var h = harness(limit: 55, percent: 100)
        h.isChargingOverride = false
        h.batteryPowerW = 0
        let waiting = h.evaluate()
        XCTAssertEqual(waiting.mode, .lowering)
        XCTAssertEqual(waiting.message, StatusText.bypassAboveLimit(limit: 55, now: 100))
        assertHardware(waiting, charging: true, adapter: true)
        XCTAssertFalse(waiting.preventIdleSleep)

        h.batteryPowerW = -8
        h.adapterPowerInW = 0
        for percent in [99, 80, 57] {
            h.percent = percent
            let d = h.advance(600)
            XCTAssertEqual(d.mode, .lowering, "at \(percent)%: macOS draining is not a weak adapter")
            XCTAssertEqual(d.message, StatusText.bypassLowering(limit: 55, now: percent))
        }
        XCTAssertFalse(h.events.contains(.limitReached(55)))

        h.percent = 56
        XCTAssertEqual(h.advance(600).mode, .lowering, "still on its way at the last point")
        h.percent = 55
        h.batteryPowerW = 0
        let held = h.advance(600)
        XCTAssertEqual(held.mode, .limitReached)
        XCTAssertEqual(held.message, StatusText.bypassHold(limit: 55))
        XCTAssertFalse(held.events.contains(.limitReached(55)), "the battery came down from above")
    }

    // MARK: Automatic discharge

    func testAutomaticDischargeDoesNotRunUnderBypass() {
        var h = harness(percent: 95) { $0.automaticDischarge = true }
        h.isChargingOverride = false
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .lowering)
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testARunningAutomaticDischargeStopsWhenBypassTakesOver() {
        var h = harness(percent: 90, bypass: false) { $0.automaticDischarge = true }
        XCTAssertEqual(h.evaluate().mode, .discharging)
        h.config.bypassMode = true
        h.isChargingOverride = false
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .lowering)
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(h.state.dischargeActive)
    }

    /// The limit with Bypass off is held the old way (cutting the adapter) as before.
    func testTurningBypassOffCutsTheAdapterAgain() {
        var h = harness(percent: 83)
        h.isChargingOverride = true
        assertHardware(h.evaluate(), charging: true, adapter: true)
        h.config.bypassMode = false
        h.isChargingOverride = nil
        assertHardware(h.advance(60), charging: false, adapter: false)
    }

    // MARK: Resting below the limit

    /// macOS doesn't top the battery up by itself once the level has slipped a little under its
    /// limit (the gauge re-adjusts after a long rest: shown 60% became 58% overnight, with no
    /// current). "Charging to 60%" would then be wrong, and with "prevent sleep until the limit
    /// is reached" the Mac would be kept awake for a charge that never comes.

    /// A plugged-in battery that macOS isn't charging, with the "not charging" clock already running
    /// (the first look at the plug state starts none; the next one does).
    private func notChargingHarness(limit: Int = 60, percent: Int = 58, bypass: Bool = true,
                                    configure: (inout ChargeConfig) -> Void = { _ in }) -> Harness {
        var h = harness(limit: limit, percent: percent, bypass: bypass, configure: configure)
        h.isChargingOverride = false
        h.evaluate()
        h.advance(1)
        return h
    }

    func testBelowTheLimitWhileMacOSChargesTheBatteryItIsCharging() {
        var h = harness(limit: 60, percent: 58) { $0.sleepBehavior = .preventSleepUntilLimit }
        for _ in 0..<6 {                       // the harness charges a plugged-in battery
            let d = h.advance(60)
            XCTAssertEqual(d.mode, .charging)
            XCTAssertEqual(d.message, StatusText.charging(to: 60))
            XCTAssertTrue(d.preventIdleSleep, "charging toward the limit keeps the Mac awake, as asked")
        }
        XCTAssertNil(h.state.notChargingSince)
    }

    /// macOS needs a moment to start charging after the adapter is plugged in.
    func testNotChargingRightAfterPluggingInStillCountsAsCharging() {
        var h = harness(limit: 60, percent: 58, pluggedIn: false)
        h.evaluate()
        h.pluggedIn = true
        h.isChargingOverride = false           // macOS hasn't started yet
        XCTAssertEqual(h.advance(10).mode, .charging)
        XCTAssertEqual(h.advance(10).mode, .charging)
        XCTAssertEqual(h.advance(BypassRest.delay - 1).mode, .charging, "still within the wait")
        let d = h.advance(2)
        XCTAssertEqual(d.mode, .resting)
    }

    func testWhenMacOSDoesNotChargeTheBatteryUnderTheLimitItRests() {
        var h = notChargingHarness { $0.sleepBehavior = .preventSleepUntilLimit }
        let d = h.advance(BypassRest.delay + 1)
        XCTAssertEqual(d.mode, .resting)
        XCTAssertEqual(d.message, StatusText.bypassResting(limit: 60, now: 58))
        assertHardware(d, charging: true, adapter: true)          // nothing is held off or cut
        XCTAssertFalse(d.preventIdleSleep, "no charge to wait for: the Mac may sleep")
        XCTAssertFalse(d.events.contains(.chargingResumed(58)), "nothing resumed")
        XCTAssertFalse(d.events.contains(.limitReached(60)), "the limit isn't reached")
        XCTAssertEqual(h.state.lastMode, .resting)
    }

    func testRestingBelowTheLimitStaysRestingWhileMacOSDoesNotCharge() {
        var h = notChargingHarness()
        h.advance(BypassRest.delay + 1)
        for _ in 0..<30 {
            let d = h.advance(600)
            XCTAssertEqual(d.mode, .resting)
            XCTAssertTrue(d.adapterEnabled)
            XCTAssertTrue(d.events.isEmpty, "\(d.events)")
        }
    }

    func testItChargesAgainAsSoonAsMacOSStartsCharging() {
        var h = notChargingHarness { $0.sleepBehavior = .preventSleepUntilLimit }
        XCTAssertEqual(h.advance(BypassRest.delay + 1).mode, .resting)
        h.isChargingOverride = true            // e.g. the adapter was replugged and macOS charges again
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.message, StatusText.charging(to: 60))
        XCTAssertTrue(d.preventIdleSleep)
        XCTAssertEqual(d.events, [.chargingResumed(58)])
        XCTAssertNil(h.state.notChargingSince)
    }

    /// The battery was already resting at the limit when the gauge re-adjusted: it keeps resting,
    /// without a new wait in which it would claim to be charging.
    func testAGaugeDropWhileRestingAtTheLimitKeepsResting() {
        var h = notChargingHarness(percent: 60)
        XCTAssertEqual(h.advance(3600).mode, .limitReached)
        h.percent = 58
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .resting)
        XCTAssertTrue(d.events.isEmpty, "\(d.events)")
        h.percent = 60                         // and it is back at the limit after a plug-in top-up
        XCTAssertEqual(h.advance(10).mode, .limitReached)
    }

    func testUnpluggingRestartsTheWait() {
        var h = notChargingHarness()
        XCTAssertEqual(h.advance(BypassRest.delay + 1).mode, .resting)
        h.pluggedIn = false
        XCTAssertEqual(h.advance(30).mode, .onBattery)
        XCTAssertNil(h.state.notChargingSince)
        h.pluggedIn = true
        XCTAssertEqual(h.advance(30).mode, .charging, "macOS gets its moment to start charging again")
    }

    func testAHotBatteryThatIsNotChargingKeepsTheAdapterOn() {
        var h = harness(limit: 60, percent: 58) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.isChargingOverride = false
        for temperature in [30.0, 36, 41, 36, 34, 30] {
            h.temperature = temperature
            let d = h.advance(120)
            XCTAssertNotEqual(d.mode, .heatProtection, "at \(temperature) °C")
            XCTAssertTrue(d.adapterEnabled, "at \(temperature) °C")
        }
        XCTAssertFalse(h.state.heatHold)
    }

    /// A pause cuts the adapter, which also stops the charge: that is not macOS resting.
    func testAPauseIsNotMistakenForResting() {
        var h = notChargingHarness()
        XCTAssertTrue(h.command(.pauseCharging, value: 60).ok)
        h.adapterInputDisabledReading = true   // the live SMC value says the input is off
        for _ in 0..<5 { XCTAssertEqual(h.advance(60).mode, .paused) }
        XCTAssertNil(h.state.notChargingSince)
    }

    func testTopUpAndDischargeAreNotRestingEither() {
        var h = notChargingHarness()
        XCTAssertNotNil(h.state.notChargingSince)
        XCTAssertTrue(h.command(.startTopUp).ok)
        XCTAssertEqual(h.advance(BypassRest.delay + 1).mode, .topUp)
        XCTAssertNil(h.state.notChargingSince)
    }

    func testWithoutBypassTheBatteryUnderTheLimitStaysCharging() {
        var h = notChargingHarness(bypass: false)
        let d = h.advance(BypassRest.delay + 1)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertNil(h.state.notChargingSince)
    }

    /// A clock that moved backwards must not make the battery rest early or leave a timer in the future.
    func testAClockThatMovedBackwardsRestartsTheWait() {
        var h = notChargingHarness()
        XCTAssertEqual(h.advance(BypassRest.delay + 1).mode, .resting)
        XCTAssertEqual(h.advance(-3600).mode, .charging)
        XCTAssertEqual(h.state.notChargingSince, h.now)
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

    /// Helpers 1.3.0–1.3.4 saved `nativeHoldFailed` when their safety net took over; the state
    /// file of a helper stuck there loads, and Bypass holds again at once.
    func testAStateFileWithTheOldFallbackFlagLoadsAndBypassHoldsAgain() throws {
        let old = Data(#"{"nativeHoldFailed":true,"sailingHold":true,"lastMode":"sailing","lastLimit":55,"appliedAdapterEnabled":false}"#.utf8)
        var h = harness(limit: 55, percent: 53)
        h.state = try JSONDecoder().decode(ControllerState.self, from: old)
        h.isChargingOverride = false
        let d = h.evaluate()
        XCTAssertNotEqual(d.mode, .sailing)
        assertHardware(d, charging: true, adapter: true)
    }

    func testTheNotChargingTimeSurvivesARestart() throws {
        var state = ControllerState()
        state.notChargingSince = Date(timeIntervalSince1970: 1_800_000_000)
        let decoded = try JSONDecoder().decode(ControllerState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.notChargingSince, state.notChargingSince)
        let old = try JSONDecoder().decode(ControllerState.self, from: Data("{}".utf8))
        XCTAssertNil(old.notChargingSince, "state files from before 1.3.3 still load")
    }

    func testTheRestingModeHasATitleAndSurvivesTheStatusRoundTrip() throws {
        XCTAssertEqual(ControlMode.resting.title, "Resting")
        let status = HelperStatus.preview(mode: .resting, limit: 60)
        let decoded = try IPCCodec.decoder.decode(HelperStatus.self, from: IPCCodec.encoder.encode(status))
        XCTAssertEqual(decoded.mode, .resting)
        XCTAssertFalse(decoded.statusMessage.isEmpty)
    }
}
