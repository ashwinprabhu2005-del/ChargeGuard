import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// Manual discharge (rule 5 + startDischarge/stopDischarge commands).
final class ManualDischargeTests: XCTestCase {
    func testRejectedWithoutAdapterControl() {
        var h = Harness(percent: 95, capabilities: .limitOnly)
        let result = h.command(.startDischarge)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "This Mac doesn't support discharging while plugged in")
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testRejectedAtOrBelowTheTarget() {
        var h = Harness(percent: 80)
        let result = h.command(.startDischarge)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Battery is already at or below 80%")
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testRejectedWhenControlIsOff() {
        var h = Harness(percent: 95) { $0.controlEnabled = false }
        let result = h.command(.startDischarge)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Charge control is off — turn it on first")
    }

    func testRejectedWithoutALimit() {
        var h = Harness(limit: 100, percent: 100)
        let result = h.command(.startDischarge)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Set a charge limit below 100% to discharge to it")
    }

    func testRejectedDuringCalibration() {
        var h = Harness(percent: 95)
        XCTAssertTrue(h.command(.startCalibration).ok)
        let result = h.command(.startDischarge)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Calibration is running — cancel it first")
    }

    func testDisablesTheAdapterAndKeepsTheMacAwake() {
        var h = Harness(percent: 91)
        let result = h.command(.startDischarge)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Discharging to 80%")
        XCTAssertEqual(result.events, [.dischargeStarted(automatic: false)])
        XCTAssertFalse(h.state.dischargeIsAutomatic)

        let d = h.evaluate()
        XCTAssertEqual(d.mode, .discharging)
        assertHardware(d, charging: false, adapter: false)
        XCTAssertTrue(d.preventIdleSleep)
        XCTAssertEqual(d.message, "Discharging to 80% (now 91%)")
    }

    func testPreventSleepFollowsItsSetting() {
        var h = Harness(percent: 91) { $0.preventSleepDuringDischarge = false }
        h.command(.startDischarge)
        XCTAssertFalse(h.evaluate().preventIdleSleep)
    }

    func testEndsAtTheTargetAndFallsThroughInTheSameEvaluation() {
        var h = Harness(percent: 81)
        h.command(.startDischarge)
        XCTAssertEqual(h.evaluate().mode, .discharging)
        h.percent = 80
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: false, adapter: true)
        XCTAssertEqual(d.events, [.dischargeFinished(80)])
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testSimulatedDischargeStopsAtTheLimit() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        let decisions = h.simulate(minutes: 60)
        XCTAssertEqual(h.percent, 80)
        XCTAssertEqual(h.lastDecision?.mode, .limitReached)
        XCTAssertEqual(decisions.flatMap(\.events), [.dischargeFinished(80)])
    }

    func testRaisingTheLimitMidDischargeEndsIt() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        h.config.chargeLimit = 95
        let d = h.advance(10)
        XCTAssertEqual(d.events, [.dischargeFinished(90)])
        XCTAssertEqual(d.mode, .charging)
        XCTAssertTrue(d.adapterEnabled)
    }

    func testLoweringTheLimitMidDischargeExtendsIt() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        h.config.chargeLimit = 60
        h.percent = 79
        let d = h.advance(600)
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertEqual(d.message, "Discharging to 60% (now 79%)")
    }

    func testSetLimit100MidDischargeEndsIt() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        XCTAssertTrue(h.command(.setLimit, value: 100).ok)
        let d = h.advance(10)
        XCTAssertEqual(d.events, [.dischargeFinished(90)])
        XCTAssertTrue(d.adapterEnabled)
        XCTAssertTrue(d.chargingEnabled)
    }

    func testContinuesAfterTheAdapterIsUnplugged() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        h.pluggedIn = false
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertFalse(d.adapterEnabled)
        h.simulate(minutes: 30)
        XCTAssertFalse(h.state.dischargeActive, "discharge mode still ends at the target")
        XCTAssertEqual(h.lastDecision?.mode, .onBattery)
    }

    func testEndsWhenTheHardwareLosesAdapterControl() {
        var h = Harness(percent: 90, capabilities: .limitOnly)
        h.state.dischargeActive = true
        let d = h.evaluate()
        XCTAssertEqual(d.events, [.dischargeFinished(90)])
        XCTAssertTrue(d.adapterEnabled)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testStartClearsTopUp() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        XCTAssertTrue(h.command(.startDischarge).ok)
        XCTAssertFalse(h.state.topUpActive)
        XCTAssertEqual(h.evaluate().mode, .discharging)
    }

    func testStopReenablesTheAdapter() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        let result = h.command(.stopDischarge)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Discharge stopped")
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: false, adapter: true)
        XCTAssertEqual(d.events, [], "stopping above the limit is not a 'limit reached' moment")
    }

    func testSafetyFloorHoldsEvenWithAnInvalidLimit() {
        var h = Harness(limit: 5, percent: 15) // clamped to 20%
        let result = h.command(.startDischarge)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Battery is already at or below 20%")

        h.state.dischargeActive = true // e.g. a corrupted state file
        let d = h.evaluate()
        XCTAssertTrue(d.adapterEnabled)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testWithoutAReadingTheNextEvaluationChecksTheTarget() {
        var h = Harness(percent: 70)
        XCTAssertTrue(h.command(.startDischarge, includeReading: false).ok)
        let d = h.evaluate()
        XCTAssertTrue(d.adapterEnabled)
        XCTAssertEqual(d.events, [.dischargeFinished(70)])
    }
}

/// Automatic discharge and its suppression after a user stop.
final class AutomaticDischargeTests: XCTestCase {
    private func autoHarness(percent: Int, pluggedIn: Bool = true,
                             capabilities: HardwareCapabilities = .full) -> Harness {
        Harness(percent: percent, pluggedIn: pluggedIn, capabilities: capabilities) { $0.automaticDischarge = true }
    }

    func testStartsTwoPointsAboveTheLimit() {
        var h = autoHarness(percent: 82)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertEqual(d.events, [.dischargeStarted(automatic: true)])
        assertHardware(d, charging: false, adapter: false)
        XCTAssertTrue(h.state.dischargeActive)
        XCTAssertTrue(h.state.dischargeIsAutomatic)
    }

    func testIgnoresTheUsualOnePercentOvershoot() {
        var h = autoHarness(percent: 81)
        XCTAssertEqual(h.evaluate().mode, .limitReached)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testNeedsAdapterControl() {
        var h = autoHarness(percent: 95, capabilities: .limitOnly)
        XCTAssertEqual(h.evaluate().mode, .limitReached)
    }

    func testNeverStartsOnBattery() {
        var h = autoHarness(percent: 95, pluggedIn: false)
        XCTAssertEqual(h.evaluate().mode, .onBattery)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testSimulationDrainsToTheLimitThenHolds() {
        var h = autoHarness(percent: 95)
        XCTAssertEqual(h.evaluate().events, [.dischargeStarted(automatic: true)])
        let decisions = h.simulate(minutes: 120)
        XCTAssertEqual(h.percent, 80)
        XCTAssertEqual(h.lastDecision?.mode, .limitReached)
        XCTAssertEqual(decisions.flatMap(\.events), [.dischargeFinished(80)])
    }

    func testStoppingSuppressesAnImmediateRestart() {
        var h = autoHarness(percent: 90)
        h.evaluate()
        XCTAssertTrue(h.command(.stopDischarge).ok)
        XCTAssertTrue(h.state.automaticDischargeSuppressed)
        for _ in 0..<5 {
            let d = h.advance(60)
            XCTAssertEqual(d.mode, .limitReached)
            XCTAssertTrue(d.adapterEnabled)
            XCTAssertEqual(d.events, [])
        }
    }

    func testSuppressionEndsBelowLimitPlusTwo() {
        var h = autoHarness(percent: 90)
        h.evaluate()
        h.command(.stopDischarge)
        h.advance(60)
        h.percent = 81
        h.advance(60)
        XCTAssertFalse(h.state.automaticDischargeSuppressed)
        h.percent = 82
        XCTAssertEqual(h.advance(60).events, [.dischargeStarted(automatic: true)])
    }

    func testSuppressionEndsWhenTheAdapterIsUnpluggedAndReplugged() {
        var h = autoHarness(percent: 90)
        h.evaluate()
        h.command(.stopDischarge)
        h.advance(60)
        h.advance(60)
        h.pluggedIn = false
        XCTAssertEqual(h.advance(60).mode, .onBattery)
        XCTAssertFalse(h.state.automaticDischargeSuppressed)
        h.pluggedIn = true
        XCTAssertEqual(h.advance(60).events, [.dischargeStarted(automatic: true)])
    }

    func testSuppressionEndsWhenTheLimitChanges() {
        var h = autoHarness(percent: 90)
        h.evaluate()
        h.command(.stopDischarge)
        h.advance(60)
        h.config.chargeLimit = 70
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertEqual(d.events, [.dischargeStarted(automatic: true)])
    }

    /// macOS may report "no adapter" while the adapter input is disabled. The controller must
    /// not mistake the reading flipping back after a stop for a real plug-in.
    func testSuppressionSurvivesTheUnreliablePlugSignalAfterAStop() {
        var h = autoHarness(percent: 90)
        h.reportsUnpluggedWhileAdapterDisabled = true
        XCTAssertEqual(h.evaluate().mode, .discharging)
        XCTAssertFalse(h.reading.pluggedIn)
        XCTAssertEqual(h.advance(60).mode, .discharging, "an untrusted 'unplugged' reading changes nothing")

        h.command(.stopDischarge)
        for _ in 0..<4 {
            let d = h.advance(60)
            XCTAssertEqual(d.mode, .limitReached)
            XCTAssertTrue(d.adapterEnabled)
            XCTAssertEqual(d.events, [])
        }
        XCTAssertTrue(h.state.automaticDischargeSuppressed)
    }

    func testTurningTheSettingOffStopsARunningAutomaticDischarge() {
        var h = autoHarness(percent: 90)
        h.evaluate()
        h.config.automaticDischarge = false
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertTrue(d.adapterEnabled)
        XCTAssertEqual(d.events, [])
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testManualStartTakesOverARunningAutomaticDischarge() {
        var h = autoHarness(percent: 90)
        h.evaluate()
        let result = h.command(.startDischarge)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Discharge is already running")
        XCTAssertFalse(h.state.dischargeIsAutomatic)
        h.config.automaticDischarge = false
        XCTAssertEqual(h.advance(60).mode, .discharging)
    }

    func testStoppingAManualDischargeDoesNotStartAnAutomaticOne() {
        var h = Harness(percent: 95)
        h.command(.startDischarge)
        h.evaluate()
        h.config.automaticDischarge = true
        h.command(.stopDischarge)
        XCTAssertEqual(h.advance(60).mode, .limitReached)
        XCTAssertFalse(h.state.dischargeActive)
    }
}
