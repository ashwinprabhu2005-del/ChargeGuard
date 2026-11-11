import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// MagSafe LED mapping per mode.
final class LEDMappingTests: XCTestCase {
    private func ledHarness(percent: Int, pluggedIn: Bool = true, capabilities: HardwareCapabilities = .full,
                            configure: (inout ChargeConfig) -> Void = { _ in }) -> Harness {
        Harness(percent: percent, pluggedIn: pluggedIn, capabilities: capabilities) {
            $0.ledMode = .chargeAware
            configure(&$0)
        }
    }

    func testSystemModeLeavesTheLEDToMacOS() {
        var h = Harness(percent: 50)
        XCTAssertEqual(h.evaluate().led, .system)
        h.percent = 90
        h.command(.startDischarge)
        XCTAssertEqual(h.advance(10).led, .system)
    }

    func testAlwaysOffIsOffInEveryControlledMode() {
        var h = Harness(percent: 50) { $0.ledMode = .alwaysOff }
        XCTAssertEqual(h.evaluate().led, .off)
        h.percent = 80
        XCTAssertEqual(h.advance(10).led, .off)
        h.percent = 90
        h.command(.startDischarge)
        XCTAssertEqual(h.advance(10).led, .off)
    }

    func testChargingIsOrange() {
        var h = ledHarness(percent: 50)
        XCTAssertEqual(h.evaluate().led, .orange)
    }

    func testChargingModeWithoutCurrentShowsTheHoldColour() {
        var h = ledHarness(percent: 50)
        h.isChargingOverride = false
        XCTAssertEqual(h.evaluate().led, .green)
    }

    func testLimitReachedIsGreenOrOrange() {
        var green = ledHarness(percent: 80)
        XCTAssertEqual(green.evaluate().led, .green)
        var orange = ledHarness(percent: 80) { $0.ledIndicateChargeLimit = false }
        XCTAssertEqual(orange.evaluate().led, .orange)
    }

    func testEveryHoldingModeShowsTheHoldColour() {
        var sailing = ledHarness(percent: 80) { $0.sailingMode = true }
        sailing.evaluate()
        sailing.percent = 78
        let sailingDecision = sailing.advance(600)
        XCTAssertEqual(sailingDecision.mode, .sailing)
        XCTAssertEqual(sailingDecision.led, .green)

        var paused = ledHarness(percent: 50)
        paused.command(.pauseCharging, value: 30)
        XCTAssertEqual(paused.evaluate().led, .green)

        var hot = ledHarness(percent: 50) { $0.heatProtection = true }
        hot.temperature = 45
        XCTAssertEqual(hot.evaluate().led, .green)

        var full = ledHarness(percent: 100) { $0.chargeLimit = 100 }
        XCTAssertEqual(full.evaluate().led, .green)
    }

    func testDischargeBlinksOrIsSolidOrange() {
        var blink = ledHarness(percent: 90)
        blink.command(.startDischarge)
        XCTAssertEqual(blink.evaluate().led, .orangeBlinkSlow)

        var solid = ledHarness(percent: 90) { $0.ledBlinkDuringDischarge = false }
        solid.command(.startDischarge)
        XCTAssertEqual(solid.evaluate().led, .orange)
    }

    func testDischargeKeepsBlinkingWhenMacOSReportsNoAdapter() {
        var h = ledHarness(percent: 90)
        h.reportsUnpluggedWhileAdapterDisabled = true
        h.command(.startDischarge)
        h.evaluate()
        XCTAssertEqual(h.advance(60).led, .orangeBlinkSlow)
    }

    func testUnpluggedIsOff() {
        var h = ledHarness(percent: 50, pluggedIn: false)
        XCTAssertEqual(h.evaluate().led, .off)
    }

    func testTopUpIsOrangeThenGreenWhenFull() {
        var h = ledHarness(percent: 90)
        h.command(.startTopUp)
        XCTAssertEqual(h.evaluate().led, .orange)
        h.percent = 100
        XCTAssertEqual(h.advance(60).led, .green)
    }

    func testCalibrationStepsMapToTheirActivity() {
        var h = ledHarness(percent: 60)
        h.command(.startCalibration)
        XCTAssertEqual(h.evaluate().led, .orange, "charge step")
        h.percent = 100
        XCTAssertEqual(h.advance(60).led, .orangeBlinkSlow, "discharge step")
        h.percent = 10
        XCTAssertEqual(h.advance(60).led, .orange, "recharge step")
        h.percent = 100
        XCTAssertEqual(h.advance(60).led, .green, "hold at full")
    }

    func testMacsWithoutAMagSafeLEDAlwaysGetSystem() {
        var h = ledHarness(percent: 90, capabilities: .noLED)
        XCTAssertEqual(h.evaluate().led, .system)
        h.command(.startDischarge)
        XCTAssertEqual(h.advance(10).led, .system)
    }

    func testControlOffAndUnsupportedHardwareGetSystem() {
        var off = Harness(percent: 50) {
            $0.ledMode = .alwaysOff
            $0.controlEnabled = false
        }
        XCTAssertEqual(off.evaluate().led, .system)

        var unsupported = Harness(percent: 50, capabilities: .unsupported) { $0.ledMode = .alwaysOff }
        XCTAssertEqual(unsupported.evaluate().led, .system)
    }
}

/// `preventIdleSleep` rules.
final class IdleSleepPreventionTests: XCTestCase {
    func testNotPreventedWhileChargingByDefault() {
        var h = Harness(percent: 50)
        XCTAssertFalse(h.evaluate().preventIdleSleep)
    }

    func testPreventSleepUntilLimitWhileCharging() {
        var h = Harness(percent: 50) { $0.sleepBehavior = .preventSleepUntilLimit }
        XCTAssertTrue(h.evaluate().preventIdleSleep)
        h.percent = 80
        XCTAssertFalse(h.advance(60).preventIdleSleep, "released at the limit")
    }

    func testPreventSleepUntilLimitDoesNothingOnBatteryOrWhilePaused() {
        var battery = Harness(percent: 50, pluggedIn: false) { $0.sleepBehavior = .preventSleepUntilLimit }
        XCTAssertFalse(battery.evaluate().preventIdleSleep)

        var paused = Harness(percent: 50) { $0.sleepBehavior = .preventSleepUntilLimit }
        paused.command(.pauseCharging, value: 30)
        XCTAssertFalse(paused.evaluate().preventIdleSleep)
    }

    func testPreventSleepUntilLimitWithLimit100LastsUntilFull() {
        var h = Harness(limit: 100, percent: 90) { $0.sleepBehavior = .preventSleepUntilLimit }
        XCTAssertTrue(h.evaluate().preventIdleSleep)
        h.percent = 100
        XCTAssertFalse(h.advance(60).preventIdleSleep)
    }

    func testEachActivityUsesItsOwnPreference() {
        var discharge = Harness(percent: 90) {
            $0.preventSleepDuringDischarge = true
            $0.preventSleepDuringCalibration = false
            $0.preventSleepDuringTopUp = false
        }
        discharge.command(.startDischarge)
        XCTAssertTrue(discharge.evaluate().preventIdleSleep)

        var calibration = Harness(percent: 60) {
            $0.preventSleepDuringDischarge = false
            $0.preventSleepDuringCalibration = true
        }
        calibration.command(.startCalibration)
        XCTAssertTrue(calibration.evaluate().preventIdleSleep)

        var topUp = Harness(percent: 60) {
            $0.preventSleepDuringCalibration = true
            $0.preventSleepDuringTopUp = true
        }
        topUp.command(.startTopUp)
        XCTAssertTrue(topUp.evaluate().preventIdleSleep)
    }
}
