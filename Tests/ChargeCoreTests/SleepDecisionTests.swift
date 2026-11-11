import XCTest
@testable import ChargeCore
import ChargeGuardShared

final class SleepDecisionTests: XCTestCase {
    func testManualDischargeIsSuspendedForSleepAndResumesAfterWake() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        assertHardware(h.evaluate(), charging: false, adapter: false)

        let asleep = h.sleep()
        assertHardware(asleep, charging: false, adapter: true)
        XCTAssertFalse(asleep.preventIdleSleep)
        XCTAssertTrue(h.state.dischargeActive, "flags stay so the discharge resumes after wake")

        let awake = h.advance(3600)
        XCTAssertEqual(awake.mode, .discharging)
        assertHardware(awake, charging: false, adapter: false)
    }

    func testCalibrationDischargeStepIsSuspendedForSleep() {
        var h = Harness(percent: 50)
        h.state.calibration = CalibrationState(step: .dischargeToLow, startedAt: h.now, stepStartedAt: h.now)
        let asleep = h.sleep()
        assertHardware(asleep, charging: false, adapter: true)
        XCTAssertEqual(h.state.calibration?.step, .dischargeToLow)
    }

    func testContinueAsBeforeKeepsCharging() {
        var h = Harness(percent: 50)
        let asleep = h.sleep()
        assertHardware(asleep, charging: true, adapter: true)
    }

    /// Unplugged above the limit, lid closed, then plugged in overnight: powerd doesn't wake
    /// the Mac for that, so charging must already be off when it goes to sleep.
    func testSleepingOnBatteryAboveTheLimitLeavesChargingOff() {
        var h = Harness(percent: 85, pluggedIn: false)
        XCTAssertEqual(h.sleep().chargingEnabled, false)
        h.pluggedIn = true
        XCTAssertFalse(h.reading.isCharging, "the adapter connected during sleep doesn't charge")
    }

    func testSleepingAtTheLimitLeavesChargingOffWhateverTheSleepBehavior() {
        for behavior in SleepBehavior.allCases {
            var h = Harness(percent: 80) { $0.sleepBehavior = behavior }
            XCTAssertFalse(h.sleep().chargingEnabled, "\(behavior)")
        }
    }

    func testTopUpKeepsChargingThroughSleepAboveTheLimit() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        h.evaluate()
        XCTAssertTrue(h.sleep().chargingEnabled, "the user asked to charge past the limit")
    }

    func testCalibrationChargeStepKeepsChargingThroughSleepAboveTheLimit() {
        var h = Harness(percent: 90)
        h.command(.startCalibration)
        h.evaluate()
        XCTAssertTrue(h.sleep().chargingEnabled)
    }

    func testStopChargingBeforeSleep() {
        var h = Harness(percent: 50) { $0.sleepBehavior = .stopChargingBeforeSleep }
        XCTAssertTrue(h.evaluate().chargingEnabled)
        let asleep = h.sleep()
        assertHardware(asleep, charging: false, adapter: true)
        XCTAssertEqual(h.state.lastChargingToggleAt, h.now, "bookkeeping follows the applied sleep values")

        let awake = h.advance(1800)
        XCTAssertEqual(awake.mode, .charging)
        XCTAssertTrue(awake.chargingEnabled, "charging resumes after wake without a debounce")
    }

    func testStopChargingBeforeSleepIsIgnoredWhenControlIsOff() {
        var h = Harness(percent: 50) {
            $0.sleepBehavior = .stopChargingBeforeSleep
            $0.controlEnabled = false
        }
        assertHardware(h.sleep(), charging: true, adapter: true)
    }

    func testStopChargingBeforeSleepIsIgnoredOnUnsupportedHardware() {
        var h = Harness(percent: 50, capabilities: .unsupported) { $0.sleepBehavior = .stopChargingBeforeSleep }
        assertHardware(h.sleep(), charging: true, adapter: true)
    }

    func testLEDOffWhileSleeping() {
        var h = Harness(percent: 80) {
            $0.ledMode = .chargeAware
            $0.ledOffWhileSleeping = true
        }
        XCTAssertEqual(h.evaluate().led, .green)
        XCTAssertEqual(h.sleep().led, .off)
    }

    func testLEDOffWhileSleepingLeavesSystemControlAlone() {
        var system = Harness(percent: 80) { $0.ledOffWhileSleeping = true }
        XCTAssertEqual(system.sleep().led, .system)

        var off = Harness(percent: 80) {
            $0.ledMode = .chargeAware
            $0.ledOffWhileSleeping = true
            $0.controlEnabled = false
        }
        XCTAssertEqual(off.sleep().led, .system)
    }

    func testNeverPreventsSleep() {
        var h = Harness(percent: 50) { $0.sleepBehavior = .preventSleepUntilLimit }
        XCTAssertTrue(h.evaluate().preventIdleSleep)
        XCTAssertFalse(h.sleep().preventIdleSleep)
    }

    /// Whatever the configuration and state, the adapter is never left disabled for sleep.
    func testNeverLeavesTheAdapterDisabledAcrossRandomSituations() {
        var rng = SeededGenerator(seed: 0xC0FFEE)
        for iteration in 0..<1000 {
            var h = Harness(limit: Int.random(in: 20...100, using: &rng), percent: Int.random(in: 0...100, using: &rng),
                            pluggedIn: Bool.random(using: &rng),
                            capabilities: [.full, .limitOnly, .noLED, .unsupported].randomElement(using: &rng)!) {
                $0.controlEnabled = Int.random(in: 0..<5, using: &rng) > 0
                $0.automaticDischarge = Bool.random(using: &rng)
                $0.sailingMode = Bool.random(using: &rng)
                $0.heatProtection = Bool.random(using: &rng)
                $0.sleepBehavior = SleepBehavior.allCases.randomElement(using: &rng)!
                $0.ledMode = MagSafeLEDMode.allCases.randomElement(using: &rng)!
                $0.ledOffWhileSleeping = Bool.random(using: &rng)
            }
            h.temperature = Double.random(in: 20...45, using: &rng)
            h.reportsUnpluggedWhileAdapterDisabled = Bool.random(using: &rng)
            h.state.dischargeActive = Bool.random(using: &rng)
            h.state.dischargeIsAutomatic = h.state.dischargeActive && Bool.random(using: &rng)
            h.state.topUpActive = Int.random(in: 0..<4, using: &rng) == 0
            if Int.random(in: 0..<3, using: &rng) == 0 {
                let step = CalibrationStep.allCases.randomElement(using: &rng)!
                h.state.calibration = CalibrationState(step: step, startedAt: h.now, stepStartedAt: h.now,
                                                       holdStartedAt: h.now)
            }
            h.state.appliedAdapterEnabled = [nil, true, false].randomElement(using: &rng)!
            if Bool.random(using: &rng) { h.evaluate() }

            let config = h.config.validated()
            let asleep = h.sleep()
            XCTAssertTrue(asleep.adapterEnabled, "iteration \(iteration)")
            XCTAssertFalse(asleep.preventIdleSleep, "iteration \(iteration)")
            if config.controlEnabled && h.capabilities.supportsChargeLimit && config.sleepBehavior == .stopChargingBeforeSleep {
                XCTAssertFalse(asleep.chargingEnabled, "iteration \(iteration)")
            }
            if asleep.mode == .discharging {
                XCTAssertFalse(asleep.chargingEnabled, "a suspended discharge must not start charging")
            }
            let percent = min(max(h.reading.effectivePercent(useHardware: config.useHardwarePercentage), 0), 100)
            if config.controlEnabled && h.capabilities.supportsChargeLimit && config.hasLimit
                && percent >= config.chargeLimit && !h.state.topUpActive && h.state.calibration == nil {
                XCTAssertFalse(asleep.chargingEnabled, "iteration \(iteration): never charge past the limit asleep")
            }
        }
    }
}
