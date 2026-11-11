import XCTest
@testable import ChargeCore
import ChargeGuardShared

final class TopUpTests: XCTestCase {
    func testChargesPastTheLimitToFull() {
        var h = Harness(percent: 85)
        let result = h.command(.startTopUp)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.events, [.topUpStarted])
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .topUp)
        XCTAssertEqual(d.message, "Topping up to 100%")
        assertHardware(d, charging: true, adapter: true)
    }

    func testStaysActiveAtFullUntilUnplugged() {
        var h = Harness(percent: 99) { $0.automaticDischarge = true }
        h.command(.startTopUp)
        h.evaluate()
        h.simulate(minutes: 30)
        XCTAssertEqual(h.percent, 100)
        XCTAssertEqual(h.lastDecision?.mode, .full)
        XCTAssertEqual(h.lastDecision?.message, "Fully charged — Top Up ends when you unplug")
        XCTAssertTrue(h.lastDecision?.chargingEnabled ?? false)
        XCTAssertTrue(h.state.topUpActive, "reaching 100% must not end Top Up (automatic discharge would drain it)")
        XCTAssertFalse(h.state.dischargeActive)
    }

    func testEndsWhenTheAdapterIsUnplugged() {
        var h = Harness(percent: 100)
        h.command(.startTopUp)
        h.evaluate()
        h.pluggedIn = false
        let d = h.advance(60)
        XCTAssertEqual(d.events, [.topUpFinished])
        XCTAssertEqual(d.mode, .onBattery)
        XCTAssertFalse(h.state.topUpActive)
    }

    func testAfterUnplugAndReplugAutomaticDischargeReturnsToTheLimit() {
        var h = Harness(percent: 80) { $0.automaticDischarge = true }
        h.evaluate()
        h.command(.startTopUp)
        h.simulate(minutes: 30)
        XCTAssertEqual(h.percent, 100)
        h.pluggedIn = false
        XCTAssertEqual(h.advance(60).events, [.topUpFinished])
        h.pluggedIn = true
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertEqual(d.events, [.dischargeStarted(automatic: true)])
    }

    func testStartedOnBatteryWaitsForTheAdapter() {
        var h = Harness(percent: 60, pluggedIn: false)
        XCTAssertTrue(h.command(.startTopUp).ok)
        let waiting = h.evaluate()
        XCTAssertEqual(waiting.mode, .onBattery)
        XCTAssertEqual(waiting.message, "On battery — Top Up continues when plugged in")
        XCTAssertFalse(waiting.preventIdleSleep)
        XCTAssertTrue(h.state.topUpActive)

        h.pluggedIn = true
        XCTAssertEqual(h.advance(60).mode, .topUp, "plugging in is not an unplug")
        XCTAssertTrue(h.state.topUpActive)
    }

    func testRejectedWhenControlIsOff() {
        var h = Harness(percent: 60) { $0.controlEnabled = false }
        let result = h.command(.startTopUp)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Charge control is off — turn it on first")
        XCTAssertFalse(h.state.topUpActive)
    }

    func testRejectedOnUnsupportedHardware() {
        var h = Harness(percent: 60, capabilities: .unsupported)
        let result = h.command(.startTopUp)
        XCTAssertFalse(result.ok)
        XCTAssertEqual(result.message, "Charge control is not supported on this Mac")
    }

    func testClearsDischargeAndPause() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.command(.pauseCharging, value: 30)
        XCTAssertTrue(h.command(.startTopUp).ok)
        XCTAssertFalse(h.state.dischargeActive)
        XCTAssertNil(h.state.pauseChargingUntil)
        XCTAssertEqual(h.evaluate().mode, .topUp)
    }

    func testPreventsSleepOnlyWhenEnabledAndOnlyWhileCharging() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        XCTAssertFalse(h.evaluate().preventIdleSleep, "off by default")

        h.config.preventSleepDuringTopUp = true
        XCTAssertTrue(h.advance(10).preventIdleSleep)
        h.percent = 100
        XCTAssertFalse(h.advance(10).preventIdleSleep, "nothing left to wait for once full")
    }

    func testStopReturnsToTheLimit() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        h.evaluate()
        let result = h.command(.stopTopUp)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Top Up stopped")
        XCTAssertEqual(h.advance(10).mode, .limitReached)
    }

    func testUnplugEndsTopUpEvenWhileControlIsOff() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        h.evaluate()
        h.config.controlEnabled = false
        h.advance(60)
        XCTAssertTrue(h.state.topUpActive, "turning control off through the config keeps Top Up")
        h.pluggedIn = false
        XCTAssertEqual(h.advance(60).events, [.topUpFinished])
        XCTAssertFalse(h.state.topUpActive, "re-enabling control later must not resume an unplugged Top Up")
    }

    func testRepeatedStartIsHarmless() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        let again = h.command(.startTopUp)
        XCTAssertTrue(again.ok)
        XCTAssertEqual(again.message, "Top Up is already running")
        XCTAssertEqual(again.events, [])
    }
}

final class PauseTests: XCTestCase {
    func testPausesChargingUntilItExpires() {
        var h = Harness(percent: 50)
        let result = h.command(.pauseCharging, value: 30)
        let until = referenceDate.addingTimeInterval(30 * 60)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.events, [.pauseStarted(until)])
        XCTAssertEqual(h.state.pauseChargingUntil, until)

        let paused = h.evaluate()
        XCTAssertEqual(paused.mode, .paused)
        assertHardware(paused, charging: false, adapter: true)
        XCTAssertEqual(paused.message, StatusText.paused(until: until, now: h.now))

        XCTAssertEqual(h.advance(30 * 60 - 1).mode, .paused)
        let resumed = h.advance(1)
        XCTAssertEqual(resumed.mode, .charging)
        XCTAssertEqual(resumed.events, [.pauseEnded])
        XCTAssertNil(h.state.pauseChargingUntil)
    }

    func testMessageShowsTheWallClockTime() {
        var h = Harness(percent: 50)
        h.command(.pauseCharging, value: 90)
        let message = h.evaluate().message
        XCTAssertNotNil(message.range(of: #"^Charging paused until (tomorrow )?\d{2}:\d{2}$"#, options: .regularExpression),
                        message)
    }

    func testStatusTextFormatsTimeAndDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let now = referenceDate // 08:00 UTC
        XCTAssertEqual(StatusText.paused(until: now.addingTimeInterval(6.5 * 3600), now: now, calendar: calendar),
                       "Charging paused until 14:30")
        XCTAssertEqual(StatusText.paused(until: now.addingTimeInterval(23 * 3600), now: now, calendar: calendar),
                       "Charging paused until tomorrow 07:00")
    }

    func testDefaultsToSixtyMinutes() {
        var h = Harness(percent: 50)
        XCTAssertTrue(h.command(.pauseCharging).ok)
        XCTAssertEqual(h.state.pauseChargingUntil, referenceDate.addingTimeInterval(3600))
    }

    func testDurationIsClampedToOneMinuteThroughOneDay() {
        var h = Harness(percent: 50)
        h.command(.pauseCharging, value: 5000)
        XCTAssertEqual(h.state.pauseChargingUntil, referenceDate.addingTimeInterval(24 * 3600))
        h.command(.pauseCharging, value: 0)
        XCTAssertEqual(h.state.pauseChargingUntil, referenceDate.addingTimeInterval(60))
    }

    func testPersistedFarFuturePauseIsCappedAtOneDay() {
        var h = Harness(percent: 50)
        h.state.pauseChargingUntil = referenceDate.addingTimeInterval(10 * 24 * 3600)
        XCTAssertEqual(h.evaluate().mode, .paused)
        XCTAssertEqual(h.state.pauseChargingUntil, referenceDate.addingTimeInterval(24 * 3600))
    }

    func testResumeEndsThePause() {
        var h = Harness(percent: 50)
        h.command(.pauseCharging, value: 60)
        h.evaluate()
        let result = h.command(.resumeCharging)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.events, [.pauseEnded])
        XCTAssertEqual(h.advance(1).mode, .charging)
    }

    func testResumeWithoutAPauseIsHarmless() {
        var h = Harness(percent: 50)
        let result = h.command(.resumeCharging)
        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Charging is not paused")
        XCTAssertEqual(result.events, [])
    }

    func testRejectedWhenControlIsOffOrUnsupported() {
        var off = Harness(percent: 50) { $0.controlEnabled = false }
        XCTAssertFalse(off.command(.pauseCharging, value: 30).ok)
        XCTAssertNil(off.state.pauseChargingUntil)

        var unsupported = Harness(percent: 50, capabilities: .unsupported)
        XCTAssertFalse(unsupported.command(.pauseCharging, value: 30).ok)
    }

    func testEndsARunningTopUp() {
        var h = Harness(percent: 90)
        h.command(.startTopUp)
        let result = h.command(.pauseCharging, value: 30)
        XCTAssertTrue(result.ok)
        XCTAssertTrue(result.message?.hasSuffix("(Top Up stopped)") ?? false, result.message ?? "")
        XCTAssertFalse(h.state.topUpActive)
        XCTAssertEqual(h.evaluate().mode, .paused)
    }

    func testDischargeRunsFirstAndThePauseHoldsAfterwards() {
        var h = Harness(percent: 90)
        h.command(.startDischarge)
        h.command(.pauseCharging, value: 120)
        XCTAssertEqual(h.evaluate().mode, .discharging)
        h.simulate(minutes: 30)
        XCTAssertEqual(h.percent, 80)
        XCTAssertEqual(h.lastDecision?.mode, .paused)
        XCTAssertFalse(h.lastDecision?.chargingEnabled ?? true)
    }

    func testPauseAlsoShowsOnBattery() {
        var h = Harness(percent: 50, pluggedIn: false) { $0.ledMode = .chargeAware }
        h.command(.pauseCharging, value: 30)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .paused)
        XCTAssertTrue(d.adapterEnabled)
        XCTAssertEqual(d.led, .off)
    }

    func testExpiryWhileControlIsOffIsStillReported() {
        var h = Harness(percent: 50)
        h.command(.pauseCharging, value: 1)
        h.config.controlEnabled = false
        XCTAssertEqual(h.advance(61).events, [.pauseEnded])
        XCTAssertNil(h.state.pauseChargingUntil)
    }
}
