import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// Rules 1, 2 and 7 of the priority chain, plus input sanitising.
final class ControlPriorityTests: XCTestCase {
    func testControlDisabledReturnsMacOSDefaults() {
        var h = Harness(percent: 95) {
            $0.controlEnabled = false
            $0.ledMode = .chargeAware
            $0.automaticDischarge = true
            $0.sleepBehavior = .preventSleepUntilLimit
        }
        XCTAssertEqual(h.evaluate(), ControlDecision.systemDefault)
        XCTAssertFalse(h.state.dischargeActive, "automatic discharge must not start while control is off")
    }

    func testControlDisabledThroughConfigKeepsActivityFlagsButEnablesAdapter() {
        var h = Harness(percent: 90)
        XCTAssertTrue(h.command(.startDischarge).ok)
        assertHardware(h.evaluate(), charging: false, adapter: false)

        h.config.controlEnabled = false
        let off = h.advance(10)
        XCTAssertEqual(off.mode, .disabled)
        assertHardware(off, charging: true, adapter: true)
        XCTAssertTrue(h.state.dischargeActive, "only the disableControl command clears activity flags")

        h.config.controlEnabled = true
        XCTAssertEqual(h.advance(10).mode, .discharging)
    }

    func testUnsupportedHardwareLeavesEverythingEnabled() {
        var h = Harness(percent: 95, capabilities: .unsupported) {
            $0.automaticDischarge = true
            $0.ledMode = .chargeAware
            $0.sleepBehavior = .preventSleepUntilLimit
        }
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .unsupported)
        assertHardware(d, charging: true, adapter: true)
        XCTAssertEqual(d.led, .system)
        XCTAssertFalse(d.preventIdleSleep)
        XCTAssertEqual(d.message, "Charge control is not supported on this Mac")
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testUnsupportedHardwareNeverDisablesAdapterForPersistedActivities() {
        var h = Harness(percent: 95, capabilities: .unsupported)
        h.state.dischargeActive = true
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .unsupported)
        assertHardware(d, charging: true, adapter: true)

        h.state.dischargeActive = false
        h.state.calibration = CalibrationState(step: .dischargeToLow, startedAt: h.now, stepStartedAt: h.now)
        assertHardware(h.advance(10), charging: true, adapter: true)
    }

    /// Above the limit on battery charging stays inhibited: if the adapter is connected while
    /// the Mac sleeps (powerd does not wake it for that), nothing may charge past the limit.
    func testOnBatteryAboveTheLimitHoldsChargingOffAndDoesNotDischarge() {
        var h = Harness(percent: 95, pluggedIn: false) { $0.automaticDischarge = true }
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .onBattery)
        XCTAssertEqual(d.message, "On battery")
        assertHardware(d, charging: false, adapter: true)
        XCTAssertFalse(d.preventIdleSleep)
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testOnBatteryAtTheLimitHoldsChargingOff() {
        var h = Harness(percent: 80, pluggedIn: false)
        assertHardware(h.evaluate(), charging: false, adapter: true)
    }

    func testOnBatteryBelowTheLimitKeepsChargingEnabled() {
        var h = Harness(percent: 79, pluggedIn: false)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .onBattery)
        assertHardware(d, charging: true, adapter: true)
    }

    func testOnBatteryWithoutALimitKeepsChargingEnabled() {
        var h = Harness(limit: 100, percent: 95, pluggedIn: false)
        assertHardware(h.evaluate(), charging: true, adapter: true)
    }

    func testOnBatteryInsideTheSailingBandHoldsChargingOff() {
        var h = Harness(percent: 78, pluggedIn: false) { $0.sailingMode = true } // lower bound 75
        h.state.sailingHold = true
        XCTAssertFalse(h.evaluate().chargingEnabled, "replugging inside the band must not charge")
        h.percent = 75
        XCTAssertTrue(h.advance(60).chargingEnabled, "at the lower bound charging may resume")
        h.state.sailingHold = false
        h.percent = 78
        XCTAssertTrue(h.advance(60).chargingEnabled, "below the limit without a sailing hold")
    }

    /// Unplug above the limit and plug back in: charging never turns on in between.
    func testUnplugAndReplugAboveTheLimitNeverEnablesCharging() {
        var h = Harness(percent: 85)
        XCTAssertFalse(h.evaluate().chargingEnabled)
        h.pluggedIn = false
        XCTAssertFalse(h.advance(60).chargingEnabled)
        h.pluggedIn = true
        let replugged = h.advance(60)
        XCTAssertEqual(replugged.mode, .limitReached)
        XCTAssertFalse(replugged.chargingEnabled)
    }

    func testOnBatteryResetsSailingHoldOnlyBelowLowerBound() {
        var h = Harness(percent: 78, pluggedIn: false) { $0.sailingMode = true } // lower bound 75
        h.state.sailingHold = true
        h.evaluate()
        XCTAssertTrue(h.state.sailingHold)
        h.percent = 75
        h.advance(60)
        XCTAssertTrue(h.state.sailingHold, "at the lower bound itself the hold is kept")
        h.percent = 74
        h.advance(60)
        XCTAssertFalse(h.state.sailingHold)
    }

    func testMacOSPercentageDrivesTheLimitByDefault() {
        var h = Harness(percent: 80)
        h.hardwareOffset = -3
        XCTAssertEqual(h.evaluate().mode, .limitReached)
    }

    func testHardwarePercentageDrivesTheLimitWhenEnabled() {
        var h = Harness(percent: 80) { $0.useHardwarePercentage = true }
        h.hardwareOffset = -3 // hardware 77%
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .charging)
        XCTAssertTrue(d.chargingEnabled)

        h.hardwareOffset = 0
        XCTAssertEqual(h.advance(10).mode, .limitReached)
    }

    func testFullnessUsesDisplayedPercentEvenWithHardwarePercentage() {
        var h = Harness(limit: 100, percent: 100) { $0.useHardwarePercentage = true }
        h.hardwareOffset = -4
        h.fullyChargedOverride = false
        XCTAssertEqual(h.evaluate().mode, .full)
    }

    func testOutOfRangeLimitIsClampedBeforeUse() {
        var h = Harness(limit: 5, percent: 15)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.message, "Charging to 20%")
    }

    func testOutOfRangePercentIsClamped() {
        var h = Harness(percent: 130) { $0.automaticDischarge = true }
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertEqual(d.message, "Discharging to 80% (now 100%)")
    }

    func testEvaluationRecordsBookkeeping() {
        var h = Harness(percent: 50)
        h.evaluate()
        XCTAssertEqual(h.state.lastMode, .charging)
        XCTAssertEqual(h.state.lastLimit, 80)
        XCTAssertTrue(h.state.wasPluggedIn)
        h.pluggedIn = false
        h.advance(10)
        XCTAssertFalse(h.state.wasPluggedIn)
        XCTAssertEqual(h.state.lastMode, .onBattery)
    }
}
