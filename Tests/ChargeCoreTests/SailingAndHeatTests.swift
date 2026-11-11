import XCTest
@testable import ChargeCore
import ChargeGuardShared

final class SailingModeTests: XCTestCase {
    private func sailingHarness(percent: Int = 80) -> Harness {
        Harness(percent: percent) {
            $0.sailingMode = true
            $0.sailingRange = 5
        }
    }

    func testReachingTheLimitArmsTheSailingHold() {
        var h = sailingHarness()
        XCTAssertEqual(h.evaluate().mode, .limitReached)
        XCTAssertTrue(h.state.sailingHold)
    }

    func testDriftsDownInsideTheBandWithoutCharging() {
        var h = sailingHarness()
        h.evaluate()
        for percent in [79, 78, 77, 76] {
            h.percent = percent
            let d = h.advance(600)
            XCTAssertEqual(d.mode, .sailing, "at \(percent)%")
            XCTAssertFalse(d.chargingEnabled)
            XCTAssertEqual(d.message, "Sailing — charging resumes at 75%")
        }
    }

    func testChargingResumesAtTheLowerBoundAndRunsBackToTheLimit() {
        var h = sailingHarness()
        h.evaluate()
        h.percent = 77
        h.advance(600)
        h.percent = 75
        let resumed = h.advance(600)
        XCTAssertEqual(resumed.mode, .charging)
        XCTAssertEqual(resumed.events, [.chargingResumed(75)])
        XCTAssertFalse(h.state.sailingHold)

        h.percent = 77 // climbing back up: no sailing on the way up
        XCTAssertEqual(h.advance(600).mode, .charging)
    }

    func testReturningToTheLimitFromTheBandIsNotReportedAgain() {
        var h = sailingHarness()
        h.evaluate()
        h.percent = 79
        h.advance(600)
        h.percent = 80
        let d = h.advance(600)
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertEqual(d.events, [])
    }

    func testTurningSailingOffReleasesAStaleHold() {
        var h = sailingHarness()
        h.evaluate()
        h.percent = 78
        XCTAssertEqual(h.advance(600).mode, .sailing)
        h.config.sailingMode = false
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertFalse(h.state.sailingHold)
    }

    func testLowerBoundNeverFallsBelowFifteenPercent() {
        var h = Harness(limit: 20, percent: 20) {
            $0.sailingMode = true
            $0.sailingRange = 20
        }
        XCTAssertEqual(h.config.validated().sailingLowerBound, 15)
        h.evaluate()
        h.percent = 16
        XCTAssertEqual(h.advance(600).message, "Sailing — charging resumes at 15%")
        h.percent = 15
        XCTAssertEqual(h.advance(600).mode, .charging)
    }

    func testSetLimitClearsTheSailingHold() {
        var h = sailingHarness()
        h.evaluate()
        h.percent = 78
        h.advance(600)
        XCTAssertTrue(h.command(.setLimit, value: 80).ok)
        XCTAssertFalse(h.state.sailingHold)
        XCTAssertEqual(h.advance(1).mode, .charging)
    }
}

final class HeatProtectionTests: XCTestCase {
    private func hotHarness(percent: Int = 50) -> Harness {
        Harness(percent: percent) {
            $0.heatProtection = true
            $0.maxTemperatureC = 35
        }
    }

    func testStartsAtTheMaximumTemperature() {
        var h = hotHarness()
        h.temperature = 35
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .heatProtection)
        assertHardware(d, charging: false, adapter: true)
        XCTAssertEqual(d.message, "Battery hot (35.0°C) — charging paused")
        XCTAssertEqual(d.events, [.heatProtectionStarted(35)])
        XCTAssertTrue(h.state.heatHold)
    }

    func testChargesJustBelowTheMaximum() {
        var h = hotHarness()
        h.temperature = 34.9
        XCTAssertEqual(h.evaluate().mode, .charging)
        XCTAssertFalse(h.state.heatHold)
    }

    func testHysteresisOfTwoDegrees() {
        var h = hotHarness()
        h.temperature = 36.4
        h.evaluate()
        for temperature in [34.9, 34.0, 33.1] {
            h.temperature = temperature
            let d = h.advance(60)
            XCTAssertEqual(d.mode, .heatProtection, "\(temperature)°C")
            XCTAssertEqual(d.events, [])
        }
        h.temperature = 33
        let cooled = h.advance(60)
        XCTAssertEqual(cooled.mode, .charging)
        XCTAssertEqual(cooled.events, [.heatProtectionEnded(33)])
    }

    func testTurningHeatProtectionOffReleasesTheHold() {
        var h = hotHarness()
        h.temperature = 40
        h.evaluate()
        h.config.heatProtection = false
        let d = h.advance(10)
        XCTAssertEqual(d.mode, .charging)
        XCTAssertEqual(d.events, [.heatProtectionEnded(40)])
        XCTAssertFalse(h.state.heatHold)
    }

    func testOffByDefault() {
        var h = Harness(percent: 50)
        h.temperature = 48
        XCTAssertEqual(h.evaluate().mode, .charging)
    }

    func testHoldSurvivesAnUnplugInsideTheHysteresisBand() {
        var h = hotHarness()
        h.temperature = 36
        h.evaluate()
        h.pluggedIn = false
        XCTAssertEqual(h.advance(60).mode, .onBattery)
        h.temperature = 34
        h.pluggedIn = true
        XCTAssertEqual(h.advance(60).mode, .heatProtection)
    }

    func testAppliesDuringTopUp() {
        var h = hotHarness(percent: 85)
        XCTAssertTrue(h.command(.startTopUp).ok)
        h.temperature = 40
        let hot = h.evaluate()
        XCTAssertEqual(hot.mode, .heatProtection)
        XCTAssertFalse(hot.chargingEnabled)
        XCTAssertEqual(hot.message, "Battery hot (40.0°C) — Top Up paused")
        XCTAssertTrue(h.state.topUpActive)

        h.temperature = 30
        XCTAssertEqual(h.advance(60).mode, .topUp)
    }

    func testUnreadableTemperatureKeepsTheCurrentHold() {
        var h = hotHarness()
        h.temperature = 40
        h.evaluate()
        h.temperature = .nan
        let d = h.advance(60)
        XCTAssertEqual(d.mode, .heatProtection)
        XCTAssertEqual(d.message, "Battery hot — charging paused")
        XCTAssertEqual(d.events, [])
    }

    func testDoesNotInterruptADischarge() {
        var h = hotHarness(percent: 90)
        XCTAssertTrue(h.command(.startDischarge).ok)
        h.temperature = 45
        XCTAssertEqual(h.evaluate().mode, .discharging)
    }

    func testTakesPriorityOverTheLimit() {
        var h = hotHarness(percent: 85)
        h.temperature = 40
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .heatProtection)
        XCTAssertEqual(d.events, [.heatProtectionStarted(40)])
        h.temperature = 30
        let cooled = h.advance(60)
        XCTAssertEqual(cooled.mode, .limitReached)
        XCTAssertEqual(cooled.events, [.heatProtectionEnded(30), .limitReached(80)])
    }
}
