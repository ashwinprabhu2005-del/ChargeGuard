import XCTest
@testable import ChargeCore
import ChargeGuardShared

final class CalibrationTests: XCTestCase {
    /// A harness already in `step` (as if calibration had progressed there).
    private func harness(in step: CalibrationStep, percent: Int, pluggedIn: Bool = true,
                         configure: (inout ChargeConfig) -> Void = { _ in }) -> Harness {
        var h = Harness(percent: percent, pluggedIn: pluggedIn, configure: configure)
        h.state.calibration = CalibrationState(step: step, startedAt: h.now, stepStartedAt: h.now,
                                               holdStartedAt: step == .holdAtFull ? h.now : nil)
        return h
    }

    // MARK: Starting

    func testStartRejectedWithoutDischargeSupport() {
        var h = Harness(percent: 60, capabilities: .limitOnly)
        let result = h.command(.startCalibration)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Calibration needs charge limiting and discharge support, which this Mac doesn't have")
        XCTAssertNil(h.state.calibration)
    }

    func testStartRejectedWhenControlIsOff() {
        var h = Harness(percent: 60) { $0.controlEnabled = false }
        XCTAssertFalse(h.command(.startCalibration).ok)
        XCTAssertNil(h.state.calibration)
    }

    func testStartClearsOtherActivities() {
        var h = Harness(percent: 60)
        h.command(.startTopUp)
        h.command(.pauseCharging, value: 30)
        h.state.sailingHold = true
        let result = h.command(.startCalibration)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Calibration started")
        XCTAssertEqual(result.events, [.calibrationStarted])
        XCTAssertEqual(h.state.calibration?.step, .chargeToFull)
        XCTAssertEqual(h.state.calibration?.startedAt, referenceDate)
        XCTAssertFalse(h.state.topUpActive)
        XCTAssertNil(h.state.pauseChargingUntil)
        XCTAssertFalse(h.state.sailingHold)
    }

    func testStartOnBatteryIsAllowedButNoted() {
        var h = Harness(percent: 60, pluggedIn: false)
        let result = h.command(.startCalibration)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Calibration started — plug in the power adapter to begin")
    }

    func testRepeatedStartKeepsProgress() {
        var h = harness(in: .dischargeToLow, percent: 50)
        let result = h.command(.startCalibration)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Calibration is already running (step 2/5)")
        XCTAssertEqual(h.state.calibration?.step, .dischargeToLow)
    }

    func testTopUpDischargeAndPauseAreRejectedWhileCalibrating() {
        var h = Harness(percent: 90)
        h.command(.startCalibration)
        for command in [HelperCommand.startTopUp, .startDischarge, .pauseCharging] {
            let result = h.command(command, value: 30)
            XCTAssertFalse(result.ok, "\(command)")
            XCTAssertEqual(result.message, "Calibration is running — cancel it first")
        }
    }

    // MARK: Steps

    func testStepOneChargesToFull() {
        var h = Harness(percent: 60)
        h.command(.startCalibration)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .calibrating)
        XCTAssertEqual(d.message, "Calibration 1/5 — charging to 100%")
        assertHardware(d, charging: true, adapter: true)
        XCTAssertTrue(d.preventIdleSleep)
    }

    func testChargeStepWaitsForTheAdapter() {
        var h = Harness(percent: 60, pluggedIn: false)
        h.command(.startCalibration)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .calibrating)
        XCTAssertEqual(d.message, "Plug in to continue calibration")
        assertHardware(d, charging: true, adapter: true)
        XCTAssertFalse(d.preventIdleSleep, "keeping the Mac awake would only drain the battery")
        XCTAssertEqual(h.state.calibration?.step, .chargeToFull)
    }

    func testFullBatteryMovesStraightToTheDischargeStep() {
        var h = Harness(percent: 100)
        h.command(.startCalibration)
        let d = h.evaluate()
        XCTAssertEqual(d.events, [.calibrationStepChanged(.dischargeToLow)])
        XCTAssertEqual(d.message, "Calibration 2/5 — discharging to 10%")
        assertHardware(d, charging: false, adapter: false)
        XCTAssertEqual(h.state.calibration?.stepStartedAt, h.now)
    }

    func testFullnessUsesTheDisplayedPercent() {
        var h = Harness(percent: 100) { $0.useHardwarePercentage = true }
        h.hardwareOffset = -4
        h.fullyChargedOverride = false
        h.command(.startCalibration)
        XCTAssertEqual(h.evaluate().events, [.calibrationStepChanged(.dischargeToLow)])
    }

    func testDischargeToLowStopsAtTenPercent() {
        var h = harness(in: .dischargeToLow, percent: 11)
        assertHardware(h.evaluate(), charging: false, adapter: false)
        h.percent = 10
        let d = h.advance(60)
        XCTAssertEqual(d.events, [.calibrationStepChanged(.rechargeToFull)])
        XCTAssertEqual(d.message, "Calibration 3/5 — charging to 100%")
        assertHardware(d, charging: true, adapter: true)
    }

    func testDischargeToLowAlsoWorksOnBattery() {
        var h = harness(in: .dischargeToLow, percent: 30, pluggedIn: false)
        XCTAssertEqual(h.evaluate().message, "Calibration 2/5 — discharging to 10%")
        h.simulate(minutes: 30) { $0.state.calibration?.step != .dischargeToLow }
        XCTAssertEqual(h.percent, 10)
        XCTAssertEqual(h.state.calibration?.step, .rechargeToFull)
        XCTAssertEqual(h.lastDecision?.message, "Plug in to continue calibration")
        XCTAssertTrue(h.lastDecision?.adapterEnabled ?? false)

        h.pluggedIn = true
        XCTAssertEqual(h.advance(60).message, "Calibration 3/5 — charging to 100%")
    }

    func testHoldLastsOneHour() {
        var h = harness(in: .rechargeToFull, percent: 100)
        let start = h.evaluate()
        XCTAssertEqual(start.events, [.calibrationStepChanged(.holdAtFull)])
        XCTAssertEqual(start.message, "Calibration 4/5 — holding at 100% (60 min left)")
        XCTAssertEqual(h.state.calibration?.holdStartedAt, h.now)
        assertHardware(start, charging: true, adapter: true)

        XCTAssertEqual(h.advance(3599).message, "Calibration 4/5 — holding at 100% (1 min left)")
        let done = h.advance(1)
        XCTAssertEqual(done.events, [.calibrationStepChanged(.dischargeToLimit)])
        XCTAssertEqual(done.message, "Calibration 5/5 — discharging to 80%")
        assertHardware(done, charging: false, adapter: false)
    }

    func testUnpluggingDuringTheHoldRestartsIt() {
        var h = harness(in: .holdAtFull, percent: 100)
        h.evaluate()
        h.advance(1800)
        h.pluggedIn = false
        XCTAssertEqual(h.advance(60).message, "Plug in to continue calibration")
        XCTAssertNil(h.state.calibration?.holdStartedAt)

        h.pluggedIn = true
        h.percent = 99
        let recharge = h.advance(60)
        XCTAssertEqual(recharge.message, "Calibration 4/5 — charging back to 100%")
        XCTAssertTrue(recharge.chargingEnabled)

        h.percent = 100
        XCTAssertEqual(h.advance(60).message, "Calibration 4/5 — holding at 100% (60 min left)")
    }

    func testHoldStartInTheFutureRestartsTheHold() {
        var h = harness(in: .holdAtFull, percent: 100)
        h.state.calibration?.holdStartedAt = h.now.addingTimeInterval(7200)
        XCTAssertEqual(h.evaluate().message, "Calibration 4/5 — holding at 100% (60 min left)")
        XCTAssertEqual(h.state.calibration?.holdStartedAt, h.now)
    }

    func testFinalStepDischargesToTheLimitAndFinishes() {
        var h = harness(in: .dischargeToLimit, percent: 81)
        let d = h.evaluate()
        XCTAssertEqual(d.message, "Calibration 5/5 — discharging to 80%")
        assertHardware(d, charging: false, adapter: false)

        h.percent = 80
        let finished = h.advance(60)
        XCTAssertEqual(finished.events, [.calibrationFinished])
        XCTAssertEqual(finished.mode, .limitReached)
        assertHardware(finished, charging: false, adapter: true)
        XCTAssertNil(h.state.calibration)
        XCTAssertEqual(h.state.lastCalibrationDate, h.now)
    }

    func testFinalStepWithLimit100FinishesAtOnce() {
        var h = harness(in: .holdAtFull, percent: 100) { $0.chargeLimit = 100 }
        let d = h.advance(3600)
        XCTAssertEqual(d.events, [.calibrationStepChanged(.dischargeToLimit), .calibrationFinished])
        XCTAssertEqual(d.mode, .full)
        XCTAssertTrue(d.adapterEnabled)
    }

    func testCompleteRunInSimulation() {
        var h = Harness(percent: 60)
        h.command(.startCalibration)
        h.evaluate()
        var holdStartedAt: Date?
        var holdEndedAt: Date?
        var lowest = h.percent
        for _ in 0..<(10 * 60) {
            h.tickBattery()
            let before = h.state.calibration?.step
            let d = h.advance(60)
            lowest = min(lowest, h.percent)
            if !d.adapterEnabled {
                XCTAssertGreaterThan(h.percent, CGConstants.dischargeFloorPercent, "never discharge at the floor")
            }
            if before != .holdAtFull && h.state.calibration?.step == .holdAtFull { holdStartedAt = h.now }
            if before == .holdAtFull && h.state.calibration?.step != .holdAtFull { holdEndedAt = h.now }
            if h.state.calibration == nil { break }
        }
        XCTAssertEqual(h.events, [
            .calibrationStarted,
            .calibrationStepChanged(.dischargeToLow),
            .calibrationStepChanged(.rechargeToFull),
            .calibrationStepChanged(.holdAtFull),
            .calibrationStepChanged(.dischargeToLimit),
            .calibrationFinished,
        ])
        XCTAssertNil(h.state.calibration)
        XCTAssertEqual(lowest, CGConstants.calibrationLowPercent)
        XCTAssertEqual(h.percent, 80)
        XCTAssertEqual(h.lastDecision?.mode, .limitReached)
        XCTAssertEqual(h.state.lastCalibrationDate, h.now)
        if let holdStartedAt, let holdEndedAt {
            XCTAssertGreaterThanOrEqual(holdEndedAt.timeIntervalSince(holdStartedAt), CGConstants.calibrationHoldSeconds)
        } else {
            XCTFail("hold step was not observed")
        }
    }

    // MARK: Cancelling / interruptions

    func testCancelReturnsToNormalCharging() {
        var h = harness(in: .dischargeToLow, percent: 50)
        h.evaluate()
        let result = h.command(.cancelCalibration)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.events, [.calibrationCancelled("stopped by the user")])
        XCTAssertNil(h.state.calibration)
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertTrue(d.adapterEnabled)
    }

    func testDisableControlCommandCancelsCalibration() {
        var h = harness(in: .dischargeToLow, percent: 50)
        h.evaluate()
        let result = h.command(.disableControl)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.events, [.calibrationCancelled("charge control was turned off")])
        XCTAssertNil(h.state.calibration)
        XCTAssertEqual(h.advance(10), ControlDecision.systemDefault)
    }

    func testControlTurnedOffThroughConfigPausesCalibration() {
        var h = harness(in: .dischargeToLow, percent: 50)
        assertHardware(h.evaluate(), charging: false, adapter: false)
        h.config.controlEnabled = false
        let off = h.advance(10)
        XCTAssertEqual(off.mode, .disabled)
        assertHardware(off, charging: true, adapter: true)
        XCTAssertEqual(h.state.calibration?.step, .dischargeToLow)

        h.config.controlEnabled = true
        assertHardware(h.advance(10), charging: false, adapter: false)
    }

    func testCancelledWhenTheHardwareCannotDischarge() {
        var h = harness(in: .dischargeToLow, percent: 50)
        h.capabilities = .limitOnly
        let d = h.evaluate()
        XCTAssertEqual(d.events, [.calibrationCancelled("this Mac can't turn off the power adapter input")])
        XCTAssertNil(h.state.calibration)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertTrue(d.adapterEnabled)
    }

    func testHeatPausesAChargeStep() {
        var h = Harness(percent: 60) { $0.heatProtection = true }
        h.command(.startCalibration)
        h.temperature = 40
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .heatProtection)
        XCTAssertEqual(d.message, "Calibration 1/5 paused — battery hot (40.0°C)")
        XCTAssertFalse(d.chargingEnabled)
        XCTAssertTrue(d.preventIdleSleep)
        XCTAssertEqual(h.state.calibration?.step, .chargeToFull)

        h.temperature = 30
        XCTAssertEqual(h.advance(60).message, "Calibration 1/5 — charging to 100%")
    }

    func testTakesPriorityOverPersistedTopUpDischargeAndPause() {
        var h = harness(in: .chargeToFull, percent: 60)
        h.state.topUpActive = true
        h.state.dischargeActive = true
        h.state.pauseChargingUntil = h.now.addingTimeInterval(600)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .calibrating)
        XCTAssertTrue(d.chargingEnabled)
        XCTAssertFalse(h.state.topUpActive)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testPreventSleepFollowsItsSetting() {
        var h = harness(in: .dischargeToLow, percent: 50) { $0.preventSleepDuringCalibration = false }
        XCTAssertFalse(h.evaluate().preventIdleSleep)
    }

    func testCancelWhenIdleIsHarmless() {
        var h = Harness(percent: 50)
        let result = h.command(.cancelCalibration)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Calibration is not running")
        XCTAssertEqual(result.events, [])
    }
}
