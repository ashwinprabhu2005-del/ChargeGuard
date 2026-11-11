import XCTest
@testable import ChargeCore
import ChargeGuardShared

/// Long randomized runs that check safety invariants on every single decision.
final class SimulationInvariantTests: XCTestCase {
    /// Gauge noise of ±1% around the limit must not toggle the charger faster than the debounce.
    func testNoiseAroundTheLimitNeverFlapsFasterThanTheDebounce() {
        var rng = SeededGenerator(seed: 42)
        var h = Harness(percent: 80)
        h.evaluate()
        var lastEnabledAt: Date?
        var lastDisabledAt: Date? = h.lastDecision?.chargingEnabled == false ? h.now : nil
        var previous = h.lastDecision?.chargingEnabled
        for _ in 0..<2000 {
            h.percent = [79, 80, 80, 81].randomElement(using: &rng)!
            let d = h.advance(10)
            if d.chargingEnabled != previous {
                if d.chargingEnabled, let lastDisabledAt {
                    XCTAssertGreaterThanOrEqual(h.now.timeIntervalSince(lastDisabledAt),
                                                ChargeController.chargingToggleDebounce)
                }
                if d.chargingEnabled { lastEnabledAt = h.now } else { lastDisabledAt = h.now }
                previous = d.chargingEnabled
            }
            if h.percent >= 80 { XCTAssertFalse(d.chargingEnabled, "never charge at or above the limit") }
        }
        XCTAssertNotNil(lastEnabledAt, "the scenario should exercise at least one resume")
    }

    /// A random walk through commands, plug events, temperature and config changes.
    func testRandomWalkKeepsEverySafetyInvariant() {
        var rng = SeededGenerator(seed: 2027)
        var h = Harness(percent: 60) {
            $0.automaticDischarge = true
            $0.sailingMode = true
            $0.heatProtection = true
            $0.ledMode = .chargeAware
        }
        h.evaluate()
        let commands: [HelperCommand] = [.startTopUp, .stopTopUp, .startDischarge, .stopDischarge, .startCalibration,
                                         .cancelCalibration, .setLimit, .pauseCharging, .resumeCharging,
                                         .enableControl, .disableControl, .reapply]
        for step in 0..<5000 {
            switch Int.random(in: 0..<100, using: &rng) {
            case 0..<4: h.command(commands.randomElement(using: &rng)!, value: Int.random(in: 1...120, using: &rng))
            case 4..<7: h.pluggedIn.toggle()
            case 7..<10: h.temperature = Double.random(in: 25...42, using: &rng)
            case 10..<12: h.config.chargeLimit = Int.random(in: 20...100, using: &rng)
            case 12..<13: h.config.controlEnabled.toggle()
            case 13..<14: h.reportsUnpluggedWhileAdapterDisabled.toggle()
            default: break
            }
            h.tickBattery()
            let d = h.advance(60)
            let config = h.config.validated()
            let context = "step \(step), mode \(d.mode), \(h.percent)%"

            if !config.controlEnabled {
                XCTAssertEqual(d.chargingEnabled, true, context)
                XCTAssertEqual(d.adapterEnabled, true, context)
                XCTAssertEqual(d.led, .system, context)
                XCTAssertFalse(d.preventIdleSleep, context)
            }
            if !d.adapterEnabled {
                XCTAssertGreaterThan(h.percent, CGConstants.dischargeFloorPercent, context)
                XCTAssertFalse(d.chargingEnabled, "never charge with the adapter input off — \(context)")
                XCTAssertTrue(h.state.dischargeActive || h.state.calibration != nil, context)
                if h.state.dischargeActive {
                    XCTAssertGreaterThan(h.percent, config.chargeLimit, "discharge stops at the limit — \(context)")
                }
            }
            if d.mode == .charging || d.mode == .limitReached || d.mode == .sailing {
                XCTAssertFalse(h.state.topUpActive, context)
                XCTAssertNil(h.state.calibration, context)
            }
            if d.mode == .charging && config.hasLimit {
                XCTAssertLessThan(h.percent, config.chargeLimit, "charging only below the limit — \(context)")
            }
            XCTAssertFalse(h.state.topUpActive && h.state.dischargeActive, context)
            XCTAssertFalse(h.state.dischargeIsAutomatic && !h.state.dischargeActive, context)
            XCTAssertFalse(d.message.isEmpty, context)

            // Sleep at random moments: never leave the adapter disabled.
            if Int.random(in: 0..<50, using: &rng) == 0 {
                XCTAssertTrue(h.sleep().adapterEnabled, context)
            }
        }
    }
}
