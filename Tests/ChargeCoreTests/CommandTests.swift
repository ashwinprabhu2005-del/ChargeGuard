import XCTest
@testable import ChargeCore
import ChargeGuardShared

final class CommandTests: XCTestCase {
    func testSetLimitStoresTheValue() {
        var h = Harness(percent: 50)
        let result = h.command(.setLimit, value: 65)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Charge limit set to 65%")
        XCTAssertEqual(h.config.chargeLimit, 65)
    }

    func testSetLimitClampsIntoTheAllowedRange() {
        var h = Harness(percent: 50)
        let low = h.command(.setLimit, value: 10)
        XCTAssertTrue(low.ok)
        XCTAssertEqual(h.config.chargeLimit, 20)
        XCTAssertEqual(low.message, "Charge limit set to 20% (allowed range is 20–100%)")
        h.command(.setLimit, value: 150)
        XCTAssertEqual(h.config.chargeLimit, 100)
    }

    func testSetLimitRequiresAValue() {
        var h = Harness(percent: 50)
        let result = h.command(.setLimit)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Missing charge limit value")
        XCTAssertEqual(h.config.chargeLimit, 80)
    }

    func testSetLimitClearsHoldsAndDebounce() {
        var h = Harness(percent: 50)
        h.state.sailingHold = true
        h.state.automaticDischargeSuppressed = true
        h.state.lastChargingToggleAt = referenceDate
        h.command(.setLimit, value: 70)
        XCTAssertFalse(h.state.sailingHold)
        XCTAssertFalse(h.state.automaticDischargeSuppressed)
        XCTAssertNil(h.state.lastChargingToggleAt)
    }

    func testEnableControl() {
        var h = Harness(percent: 50) { $0.controlEnabled = false }
        let result = h.command(.enableControl)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Charge control is on")
        XCTAssertTrue(h.config.controlEnabled)
        XCTAssertEqual(h.evaluate().mode, .charging)
        XCTAssertEqual(h.command(.enableControl).message, "Charge control is already on")
    }

    func testDisableControlEndsEveryActivity() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.command(.pauseCharging, value: 30)
        h.state.sailingHold = true
        h.state.automaticDischargeSuppressed = true
        let result = h.command(.disableControl)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Charge control is off — macOS manages charging")
        XCTAssertEqual(result.events, [])
        XCTAssertFalse(h.config.controlEnabled)
        XCTAssertFalse(h.state.dischargeActive)
        XCTAssertFalse(h.state.topUpActive)
        XCTAssertNil(h.state.calibration)
        XCTAssertNil(h.state.pauseChargingUntil)
        XCTAssertFalse(h.state.sailingHold)
        XCTAssertFalse(h.state.automaticDischargeSuppressed)
        XCTAssertEqual(h.evaluate(), ControlDecision.systemDefault)

        // Turning it back on does not resurrect the old discharge.
        h.command(.enableControl)
        XCTAssertEqual(h.advance(10).mode, .limitReached)
    }

    func testDisableControlEndsTopUp() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        h.command(.disableControl)
        XCTAssertFalse(h.state.topUpActive)
    }

    func testReapplyChangesNothing() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        let stateBefore = h.state
        let configBefore = h.config
        let result = h.command(.reapply)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.events, [])
        XCTAssertEqual(h.state, stateBefore)
        XCTAssertEqual(h.config, configBefore)
    }

    func testStopCommandsWhileIdleAreHarmless() {
        var h = Harness(percent: 50)
        h.evaluate()
        let before = h.state
        let expectations: [(HelperCommand, String)] = [
            (.stopTopUp, "Top Up is not running"),
            (.stopDischarge, "No discharge is running"),
            (.cancelCalibration, "Calibration is not running"),
            (.resumeCharging, "Charging is not paused"),
        ]
        for (command, message) in expectations {
            let result = h.command(command)
            XCTAssertTrue(result.ok, "\(command)")
            XCTAssertEqual(result.message, message)
            XCTAssertEqual(result.events, [])
        }
        XCTAssertEqual(h.state, before)
    }

    func testRejectedCommandsDoNotChangeAnything() {
        var h = Harness(percent: 50, capabilities: .limitOnly) { $0.controlEnabled = false }
        h.evaluate()
        let stateBefore = h.state
        let configBefore = h.config
        for command in [HelperCommand.startTopUp, .startDischarge, .startCalibration, .pauseCharging] {
            let result = h.command(command, value: 30)
            XCTAssertFalse(result.ok, "\(command)")
            XCTAssertFalse(result.message?.isEmpty ?? true, "rejections explain themselves")
            XCTAssertEqual(result.events, [])
        }
        XCTAssertEqual(h.state, stateBefore)
        XCTAssertEqual(h.config, configBefore)
    }

    func testEveryCommandReturnsAMessage() {
        for command in HelperCommand.allCases {
            var h = Harness(percent: 90)
            let result = h.command(command, value: 60)
            XCTAssertFalse(result.message?.isEmpty ?? true, "\(command)")
        }
    }
}

/// The helper persists `ControllerState` (state.json) and may restart at any time.
final class PersistedStateTests: XCTestCase {
    private func roundTrip(_ state: ControllerState) throws -> ControllerState {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ControllerState.self, from: encoder.encode(state))
    }

    func testRestartResumesADischarge() throws {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.evaluate()
        h.state = try roundTrip(h.state)
        let d = h.advance(30)
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertFalse(d.adapterEnabled)
    }

    func testRestartEndsTopUpWhenUnpluggedWhileTheHelperWasDown() throws {
        var h = Harness(percent: 95)
        h.command(.startTopUp)
        h.evaluate()
        h.state = try roundTrip(h.state)
        h.pluggedIn = false
        XCTAssertEqual(h.advance(600).events, [.topUpFinished])
    }

    func testRestartReportsAPauseThatExpiredWhileDown() throws {
        var h = Harness(percent: 50)
        h.command(.pauseCharging, value: 10)
        h.evaluate()
        h.state = try roundTrip(h.state)
        let d = h.advance(3600)
        XCTAssertEqual(d.events, [.pauseEnded])
        XCTAssertEqual(d.mode, .charging)
    }

    func testRestartContinuesTheCalibrationHold() throws {
        var h = Harness(percent: 100)
        h.state.calibration = CalibrationState(step: .holdAtFull, startedAt: h.now, stepStartedAt: h.now,
                                               holdStartedAt: h.now)
        h.evaluate()
        h.state = try roundTrip(h.state)
        XCTAssertEqual(h.advance(3600).events, [.calibrationStepChanged(.dischargeToLimit)])
    }

    func testRestartKeepsTheDischargeSuppressionAndTransitionMemory() throws {
        var h = Harness(percent: 90) { $0.automaticDischarge = true }
        h.evaluate()
        h.command(.stopDischarge)
        h.advance(60)
        h.state = try roundTrip(h.state)
        XCTAssertTrue(h.state.automaticDischargeSuppressed)
        XCTAssertEqual(h.state.lastMode, .limitReached)
        XCTAssertEqual(h.state.lastLimit, 80)
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertEqual(d.events, [], "no duplicate 'limit reached' after a restart")
    }

    func testOlderStateFileWithoutNewFieldsStillWorks() throws {
        let json = #"{"dischargeActive": true, "wasPluggedIn": true, "appliedAdapterEnabled": false}"#
        var h = Harness(percent: 90)
        h.state = try JSONDecoder().decode(ControllerState.self, from: Data(json.utf8))
        XCTAssertNil(h.state.lastMode)
        XCTAssertNil(h.state.lastLimit)
        XCTAssertFalse(h.state.automaticDischargeSuppressed)
        XCTAssertEqual(h.evaluate().mode, .discharging)
    }
}
