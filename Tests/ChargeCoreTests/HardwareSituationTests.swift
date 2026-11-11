import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// Situations outside ChargeGuard's own decisions: the lid, the live adapter-input key,
/// macOS's own Charge Limit and hardware that doesn't respond.

// MARK: - Lid closed (clamshell)

final class LidClosedTests: XCTestCase {
    func testManualDischargePausesWhileTheLidIsClosedAndResumesWhenOpened() {
        var h = Harness(percent: 90)
        XCTAssertTrue(h.command(.startDischarge).ok)
        assertHardware(h.evaluate(), charging: false, adapter: false)

        h.lidClosed = true
        let paused = h.advance(10)
        assertHardware(paused, charging: false, adapter: true)
        XCTAssertEqual(paused.mode, .discharging)
        XCTAssertEqual(paused.message, "Discharge paused while the lid is closed (now 90%, target 80%)")
        XCTAssertFalse(paused.preventIdleSleep)
        XCTAssertTrue(h.state.dischargeActive, "paused, not ended")

        h.lidClosed = false
        assertHardware(h.advance(10), charging: false, adapter: false)
    }

    /// Clamshell mode: each wake (keyboard tap) must not cut the adapter again — that would
    /// put the Mac straight back to sleep.
    func testWakingWithTheLidClosedDoesNotRestartTheDischarge() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        h.lidClosed = true
        assertHardware(h.sleep(), charging: false, adapter: true)
        for _ in 0..<3 {
            assertHardware(h.advance(600), charging: false, adapter: true)
            assertHardware(h.sleep(), charging: false, adapter: true)
        }
        XCTAssertTrue(h.state.dischargeActive)
    }

    func testAutomaticDischargeDoesNotStartWithTheLidClosed() {
        var h = Harness(percent: 90) { $0.automaticDischarge = true }
        h.lidClosed = true
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: false, adapter: true)
        XCTAssertFalse(h.state.dischargeActive)

        h.lidClosed = false
        let opened = h.advance(10)
        XCTAssertEqual(opened.mode, .discharging)
        XCTAssertTrue(h.state.dischargeIsAutomatic)
    }

    func testCalibrationDischargeStepPausesWithTheLidClosed() {
        var h = Harness(percent: 50)
        h.state.calibration = CalibrationState(step: .dischargeToLow, startedAt: h.now, stepStartedAt: h.now)
        h.lidClosed = true
        let paused = h.evaluate()
        assertHardware(paused, charging: false, adapter: true)
        XCTAssertEqual(paused.mode, .calibrating)
        XCTAssertEqual(paused.message, "Calibration 2/5 — paused while the lid is closed")
        XCTAssertFalse(paused.preventIdleSleep)
        XCTAssertEqual(h.state.calibration?.step, .dischargeToLow)

        h.lidClosed = false
        assertHardware(h.advance(10), charging: false, adapter: false)
    }

    func testLidStateDoesNotAffectNormalCharging() {
        var h = Harness(percent: 50)
        h.lidClosed = true
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .charging)
        assertHardware(d, charging: true, adapter: true)
    }
}

// MARK: - Plug-signal trust from the live adapter-input key

final class LiveAdapterStateTests: XCTestCase {
    /// A failed "adapter on" write leaves the applied state unknown while the input may still
    /// be off: an "unplugged" reading then must not end Top Up.
    func testUnknownAppliedStateWithTheInputStillDisabledDistrustsUnplugReadings() {
        var h = Harness(percent: 70)
        h.command(.startTopUp)
        h.evaluate()
        h.helperApplies = false
        h.state.appliedAdapterEnabled = nil
        h.adapterInputDisabledReading = true
        h.pluggedIn = false  // what macOS may report while the input is off
        let d = h.advance(10)
        XCTAssertTrue(h.state.topUpActive)
        XCTAssertEqual(d.mode, .topUp)
        XCTAssertFalse(h.takeEvents().contains(.topUpFinished))
    }

    /// After a reboot the SMC has reset the input key, but state.json still says the adapter
    /// was disabled: the live value says the plug reading is reliable again.
    func testLiveEnabledInputTrustsTheReadingDespiteAStaleAppliedState() {
        var h = Harness(percent: 70)
        h.state.topUpActive = true
        h.state.wasPluggedIn = true
        h.state.appliedAdapterEnabled = false   // stale, from before the reboot
        h.adapterInputDisabledReading = false
        h.pluggedIn = false
        let d = h.evaluate()
        XCTAssertFalse(h.state.topUpActive, "the unplug is real and ends Top Up")
        XCTAssertTrue(h.takeEvents().contains(.topUpFinished))
        XCTAssertEqual(d.mode, .onBattery)
        XCTAssertFalse(h.state.wasPluggedIn)
    }

    /// Another tool (or macOS) disabled the input although ChargeGuard applied "on".
    func testInputDisabledByAnotherToolDistrustsUnplugReadings() {
        var h = Harness(percent: 70)
        h.command(.startTopUp)
        h.evaluate()
        XCTAssertEqual(h.state.appliedAdapterEnabled, true)
        h.adapterInputDisabledReading = true
        h.pluggedIn = false
        h.advance(10)
        XCTAssertTrue(h.state.topUpActive)
        XCTAssertTrue(h.state.wasPluggedIn)
    }

    func testWithoutALiveValueTheAppliedStateDecides() {
        var h = Harness(percent: 90)
        h.reportsUnpluggedWhileAdapterDisabled = true
        h.command(.startDischarge)
        h.evaluate()
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertTrue(h.state.wasPluggedIn, "sticky while the applied adapter state is off")
    }
}

// MARK: - Progress watchdog

final class ProgressWatchdogTests: XCTestCase {
    func testTheStallTimeoutIsNinetyMinutesOfSupervisedTime() {
        XCTAssertEqual(ProgressWatchdog.stallTimeout, 90 * 60)
        // One evaluation 90 minutes later is an unsupervised gap (e.g. sleep), not a stall.
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        XCTAssertEqual(h.advance(ProgressWatchdog.stallTimeout).mode, .discharging)
    }

    /// The adapter key has no effect: the battery never drops. The discharge must end
    /// (adapter back on, Mac allowed to sleep) instead of running forever.
    func testDischargeWithoutProgressEndsAfterTheStallTimeout() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        XCTAssertEqual(h.evaluate().mode, .discharging)
        _ = h.takeEvents()

        var minutes = 0
        var last = h.lastDecision!
        while minutes < 89 {
            last = h.advance(60)
            minutes += 1
        }
        XCTAssertEqual(last.mode, .discharging, "not yet at 89 minutes")
        XCTAssertTrue(last.preventIdleSleep)

        let ended = h.advance(60)
        XCTAssertFalse(h.state.dischargeActive)
        XCTAssertTrue(h.state.automaticDischargeSuppressed)
        XCTAssertNil(h.state.progressWatch)
        XCTAssertTrue(h.takeEvents().contains(.dischargeStalled(95)))
        XCTAssertTrue(ended.adapterEnabled)
        XCTAssertFalse(ended.preventIdleSleep)
        XCTAssertEqual(ended.mode, .limitReached, "charging stays off above the limit")
        XCTAssertFalse(ended.chargingEnabled)
    }

    func testAutomaticDischargeWithoutProgressDoesNotRestartRightAway() {
        var h = Harness(percent: 95) { $0.automaticDischarge = true }
        XCTAssertEqual(h.evaluate().mode, .discharging)
        for _ in 0..<90 { h.advance(60) }
        XCTAssertFalse(h.state.dischargeActive)
        for _ in 0..<30 { XCTAssertEqual(h.advance(60).mode, .limitReached) }
    }

    func testSlowButSteadyDischargeIsNotStopped() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        // One point every 80 minutes (a big battery on an idle Mac), evaluated every minute.
        for minute in 1...(80 * 14) {
            if minute % 80 == 0 { h.percent -= 1 }
            let d = h.advance(60)
            if h.percent > 80 { XCTAssertEqual(d.mode, .discharging, "minute \(minute)") }
        }
        XCTAssertFalse(h.takeEvents().contains { if case .dischargeStalled = $0 { return true }; return false })
    }

    /// The adapter is re-enabled for sleep, so the level doesn't drop while asleep; that time
    /// must not count as lack of progress.
    func testSleepDoesNotCountAsNoProgress() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        for _ in 0..<60 { h.advance(60) }
        h.sleep()
        h.now = h.now.addingTimeInterval(8 * 3600)
        XCTAssertEqual(h.evaluate().mode, .discharging, "woke after 8 hours")
        for _ in 0..<60 { XCTAssertEqual(h.advance(60).mode, .discharging) }
    }

    func testAStaleWatchFromBeforeARestartStartsOver() {
        var h = Harness(percent: 95)
        h.state.dischargeActive = true
        let longAgo = h.now.addingTimeInterval(-10 * 3600)
        h.state.progressWatch = ProgressWatch(activity: "discharge", percent: 95, since: longAgo, checkedAt: longAgo)
        XCTAssertEqual(h.evaluate().mode, .discharging)
        XCTAssertEqual(h.state.progressWatch?.since, h.now)
    }

    func testClockMovedBackwardsRestartsTheWatch() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        h.advance(60)
        h.now = h.now.addingTimeInterval(-3600)
        XCTAssertEqual(h.evaluate().mode, .discharging)
        XCTAssertEqual(h.state.progressWatch?.since, h.now)
    }

    /// The watch is persisted with the state: it must not change on every evaluation.
    func testWatchChangesAboutOncePerMinuteWithoutProgress() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        var changes = 0
        var previous = h.state.progressWatch
        for _ in 0..<60 {   // ten minutes at the helper's 10 s interval
            h.advance(10)
            if h.state.progressWatch != previous { changes += 1 }
            previous = h.state.progressWatch
        }
        XCTAssertLessThanOrEqual(changes, 11)
        XCTAssertGreaterThanOrEqual(changes, 9)
    }

    func testDischargeTimeoutWithTheLidClosedDoesNotAccumulate() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        h.lidClosed = true
        for _ in 0..<(3 * 60) { h.advance(60) }   // three hours paused
        h.lidClosed = false
        XCTAssertEqual(h.advance(60).mode, .discharging)
        XCTAssertTrue(h.state.dischargeActive)
    }

    /// macOS holds the charge (e.g. Optimized Battery Charging) below full: calibration step 1
    /// must not keep the Mac awake forever.
    func testCalibrationChargeStepWithoutProgressCancels() {
        var h = Harness(percent: 80)
        h.command(.startCalibration)
        XCTAssertTrue(h.evaluate().preventIdleSleep)
        for _ in 0..<89 { XCTAssertEqual(h.advance(60).mode, .calibrating) }
        let cancelled = h.advance(60)
        XCTAssertNil(h.state.calibration)
        XCTAssertFalse(cancelled.preventIdleSleep)
        XCTAssertTrue(h.takeEvents().contains {
            if case .calibrationCancelled(let why) = $0 { return why.contains("stopped charging at 80%") }
            return false
        })
        XCTAssertEqual(cancelled.mode, .limitReached)
    }

    func testCalibrationDischargeStepWithoutProgressCancels() {
        var h = Harness(percent: 60)
        h.state.calibration = CalibrationState(step: .dischargeToLow, startedAt: h.now, stepStartedAt: h.now)
        XCTAssertFalse(h.evaluate().adapterEnabled)
        for _ in 0..<89 { XCTAssertFalse(h.advance(60).adapterEnabled) }
        let cancelled = h.advance(60)
        XCTAssertNil(h.state.calibration)
        XCTAssertTrue(cancelled.adapterEnabled)
        XCTAssertTrue(h.takeEvents().contains(.calibrationCancelled("the battery level stopped dropping at 60%")))
    }

    func testCalibrationRunsToTheEndWithNormalProgress() {
        var h = Harness(percent: 70)
        h.command(.startCalibration)
        h.evaluate()
        h.simulate(minutes: 24 * 60) { $0.state.calibration == nil }
        XCTAssertNil(h.state.calibration)
        XCTAssertTrue(h.events.contains(.calibrationFinished))
    }

    func testHeatPauseDuringACalibrationChargeStepDoesNotCount() {
        var h = Harness(percent: 50) { $0.heatProtection = true }
        h.command(.startCalibration)
        h.evaluate()
        h.temperature = 40
        for _ in 0..<(3 * 60) { XCTAssertEqual(h.advance(60).mode, .heatProtection) }
        h.temperature = 30
        XCTAssertEqual(h.advance(60).mode, .calibrating)
        XCTAssertNotNil(h.state.calibration)
    }

    func testWatchIsClearedWhenNothingIsRunning() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        XCTAssertNotNil(h.state.progressWatch)
        h.command(.stopDischarge)
        h.advance(10)
        XCTAssertNil(h.state.progressWatch)
    }
}

// MARK: - macOS Charge Limit (macOS 26.4+)

final class SystemChargeLimitTests: XCTestCase {
    func testTopUpIsRefusedWhileMacOSLimitsTheCharge() {
        var h = Harness(percent: 70)
        h.systemChargeLimit = 80
        let result = h.command(.startTopUp)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message,
                       "macOS is limiting the charge to 80%, so Top Up can't reach 100% — set the Charge Limit to 100% first (System Settings › Battery › Charge Limit)")
        XCTAssertFalse(h.state.topUpActive)
    }

    func testCalibrationIsRefusedWhileMacOSLimitsTheCharge() {
        var h = Harness(percent: 70)
        h.systemChargeLimit = 85
        let result = h.command(.startCalibration)
        XCTAssertFalse(result.ok)
        XCTAssertTrue(result.message?.contains("calibration can't reach 100%") == true)
        XCTAssertNil(h.state.calibration)
    }

    func testAMacOSLimitOf100ChangesNothing() {
        var h = Harness(percent: 70)
        h.systemChargeLimit = 100
        XCTAssertTrue(h.command(.startTopUp).ok)
        let d = h.evaluate()
        XCTAssertEqual(d.message, "Topping up to 100%")
    }

    func testRunningTopUpExplainsTheMacOSLimitAndDoesNotKeepTheMacAwake() {
        var h = Harness(percent: 80) { $0.preventSleepDuringTopUp = true }
        h.command(.startTopUp)
        XCTAssertTrue(h.evaluate().preventIdleSleep)
        h.systemChargeLimit = 80   // turned on in System Settings while Top Up runs
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .topUp)
        XCTAssertEqual(d.message,
                       "Top Up stops at 80% — set the macOS Charge Limit to 100% (System Settings › Battery › Charge Limit)")
        XCTAssertFalse(d.preventIdleSleep)
    }

    func testRunningCalibrationPausesItsChargeStepWithoutKeepingTheMacAwake() {
        var h = Harness(percent: 80)
        h.command(.startCalibration)
        h.evaluate()
        h.systemChargeLimit = 80
        for _ in 0..<(3 * 60) {
            let d = h.advance(60)
            XCTAssertEqual(d.mode, .calibrating)
            XCTAssertFalse(d.preventIdleSleep)
        }
        XCTAssertEqual(h.lastDecision?.message,
                       "Calibration 1/5 — paused: macOS Charge Limit is 80%; set it to 100% (System Settings › Battery › Charge Limit)")
        XCTAssertNotNil(h.state.calibration, "waits for the user instead of giving up")

        h.systemChargeLimit = 100
        XCTAssertTrue(h.advance(60).preventIdleSleep)
    }

    func testChargingTowardAHigherLimitSaysWhereMacOSStops() {
        var h = Harness(limit: 90, percent: 70)
        h.systemChargeLimit = 80
        XCTAssertEqual(h.evaluate().message, "Charging to 90% — macOS Charge Limit stops it at 80%")

        var lower = Harness(limit: 75, percent: 70)
        lower.systemChargeLimit = 80
        XCTAssertEqual(lower.evaluate().message, "Charging to 75%")

        var noLimit = Harness(limit: 100, percent: 70)
        noLimit.systemChargeLimit = 80
        XCTAssertEqual(noLimit.evaluate().message, "Charging to 100% — macOS Charge Limit stops it at 80%")
    }
}

// MARK: - Unsupported hardware with a known reason

final class UnsupportedReasonTests: XCTestCase {
    func testTheDetectedReasonIsShownInsteadOfTheGenericLine() {
        var caps = HardwareCapabilities.unsupported
        caps.unsupportedReason = "Charge limiting is blocked by this macOS/firmware version (CHTE is an empty placeholder)"
        var h = Harness(percent: 70, capabilities: caps)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .unsupported)
        XCTAssertEqual(d.message, caps.unsupportedReason)
        XCTAssertEqual(h.command(.startTopUp).message, caps.unsupportedReason)
    }

    func testWithoutAReasonTheGenericLineIsShown() {
        var h = Harness(percent: 70, capabilities: .unsupported)
        XCTAssertEqual(h.evaluate().message, "Charge control is not supported on this Mac")
    }
}
