import XCTest
@testable import ChargeCore
import ChargeGuardShared

extension HardwareCapabilities {
    /// macOS 26.7 / 27 firmware: no charging-inhibit key, the adapter input key still works.
    static let adapterMode = HardwareCapabilities(chargingScheme: .adapterOnly, adapterScheme: .chie,
                                                  hasMagSafeLED: true, isAppleSilicon: true, canWrite: true,
                                                  modelIdentifier: "Mac17,2")
}

/// "Adapter mode": without a charging key the limit is held by cutting the adapter input at
/// the limit and restoring it a few percent lower.
final class AdapterModeTests: XCTestCase {

    private func harness(limit: Int = 80, percent: Int, pluggedIn: Bool = true,
                         configure: (inout ChargeConfig) -> Void = { _ in }) -> Harness {
        Harness(limit: limit, percent: percent, pluggedIn: pluggedIn, capabilities: .adapterMode,
                configure: configure)
    }

    // MARK: Supported, not "unsupported"

    func testIsASupportedConfiguration() {
        XCTAssertTrue(HardwareCapabilities.adapterMode.supportsChargeLimit)
        XCTAssertTrue(HardwareCapabilities.adapterMode.limitsViaAdapter)
        XCTAssertFalse(HardwareCapabilities.adapterMode.hasChargingKey)
        var h = harness(percent: 50)
        XCTAssertNotEqual(h.evaluate().mode, .unsupported)
    }

    // MARK: Hold and resume

    func testBelowTheLimitChargesNormallyWithTheAdapterOn() {
        var h = harness(percent: 50)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .charging)
        assertHardware(d, charging: true, adapter: true)
    }

    func testAtTheLimitTheAdapterInputIsCut() {
        var h = harness(percent: 80)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        assertHardware(d, charging: false, adapter: false)
        XCTAssertTrue(d.message.contains("on battery power"), d.message)
        XCTAssertTrue(d.message.contains("75%"), "the message says where charging resumes: \(d.message)")
    }

    func testAboveTheLimitTheAdapterInputIsCut() {
        var h = harness(percent: 91)
        assertHardware(h.evaluate(), charging: false, adapter: false)
    }

    func testResumesAtTheLowerBoundOfTheBand() {
        var h = harness(percent: 80)
        h.evaluate()                                   // hold
        h.percent = 78
        assertHardware(h.advance(60), charging: false, adapter: false)
        h.percent = 76
        let hold = h.advance(60)
        assertHardware(hold, charging: false, adapter: false)
        XCTAssertEqual(hold.mode, .sailing)
        h.percent = 75                                 // default band: limit − 5
        let resumed = h.advance(60)
        assertHardware(resumed, charging: true, adapter: true)
        XCTAssertEqual(resumed.mode, .charging)
    }

    func testBandFollowsALargerSailingRange() {
        var h = harness(percent: 80) { $0.sailingRange = 8 }
        h.evaluate()
        h.percent = 74
        assertHardware(h.advance(60), charging: false, adapter: false)
        h.percent = 72
        assertHardware(h.advance(60), charging: true, adapter: true)
    }

    func testTheBandIsNeverSmallerThanTheMinimum() {
        var h = harness(percent: 80) { $0.sailingRange = 1 }
        h.evaluate()
        h.percent = 78
        XCTAssertFalse(h.advance(60).adapterEnabled, "a 1-point range would flap the adapter every minute")
        h.percent = 77
        XCTAssertFalse(h.advance(60).adapterEnabled)
        h.percent = 76                                 // minimum band: limit − 4
        XCTAssertTrue(h.advance(60).adapterEnabled)
    }

    /// Over two hours the battery oscillates inside the band and the adapter does not flap.
    func testStaysInsideTheBandWithoutFlapping() {
        var h = harness(percent: 60)
        var lastAdapter = true
        var toggles = 0
        var settled: [Int] = []
        for minute in 0..<180 {
            h.tickBattery()
            let d = h.advance(60)
            if d.adapterEnabled != lastAdapter { toggles += 1; lastAdapter = d.adapterEnabled }
            if minute > 40 { settled.append(h.percent) }
        }
        XCTAssertGreaterThanOrEqual(settled.min() ?? 0, 74)
        XCTAssertLessThanOrEqual(settled.max() ?? 100, 81)
        // 60 → 80 charging, then cycles of about 10 simulated minutes (5 down, 5 up), which
        // is 2 toggles per cycle. (A real battery moves ~7× slower, so real cycles are longer.)
        XCTAssertLessThanOrEqual(toggles, 40)
    }

    func testBatteryNeverDrainsBelowTheBand() {
        var h = harness(percent: 95)
        h.simulate(minutes: 120)
        XCTAssertGreaterThanOrEqual(h.percent, 74)
    }

    // MARK: When the adapter must stay on

    func testOnBatteryTheAdapterIsLeftAlone() {
        var h = harness(percent: 90, pluggedIn: false)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .onBattery)
        XCTAssertTrue(d.adapterEnabled, "nothing to cut while unplugged")
    }

    func testPluggingInAboveTheLimitCutsTheAdapterAtOnce() {
        var h = harness(percent: 90, pluggedIn: false)
        h.evaluate()
        h.pluggedIn = true
        assertHardware(h.advance(5), charging: false, adapter: false)
    }

    func testLidClosedKeepsTheAdapterOn() {
        var h = harness(percent: 85)
        h.lidClosed = true
        XCTAssertTrue(h.evaluate().adapterEnabled, "cutting the input in clamshell mode would put the Mac to sleep")
        h.lidClosed = false
        XCTAssertFalse(h.advance(5).adapterEnabled)
    }

    func testControlOffKeepsTheAdapterOn() {
        var h = harness(percent: 90) { $0.controlEnabled = false }
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .disabled)
        assertHardware(d, charging: true, adapter: true)
    }

    func testLimit100IsPlainCharging() {
        var h = harness(limit: 100, percent: 95)
        assertHardware(h.evaluate(), charging: true, adapter: true)
    }

    func testTopUpKeepsTheAdapterOnPastTheLimit() {
        var h = harness(percent: 85)
        XCTAssertTrue(h.command(.startTopUp).ok)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .topUp)
        assertHardware(d, charging: true, adapter: true)
    }

    // MARK: Sleep

    /// A sleeping Mac is not supervised: the adapter input is always restored before sleep.
    func testSleepRestoresTheAdapterInput() {
        var h = harness(percent: 85)
        XCTAssertFalse(h.evaluate().adapterEnabled)
        XCTAssertTrue(h.sleep().adapterEnabled)
    }

    func testWakeCutsTheAdapterAgainWhenStillAboveTheLimit() {
        var h = harness(percent: 85)
        h.evaluate()
        h.sleep()
        XCTAssertFalse(h.advance(30).adapterEnabled)
    }

    // MARK: Other holds

    func testHeatProtectionCutsTheAdapter() {
        var h = harness(percent: 50) { $0.heatProtection = true; $0.maxTemperatureC = 35 }
        h.temperature = 38
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .heatProtection)
        assertHardware(d, charging: false, adapter: false)
    }

    func testPauseCutsTheAdapter() {
        var h = harness(percent: 50)
        XCTAssertTrue(h.command(.pauseCharging, value: 30).ok)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .paused)
        XCTAssertFalse(d.adapterEnabled)
        h.command(.resumeCharging)
        XCTAssertTrue(h.evaluate().adapterEnabled)
    }

    // MARK: Commands

    func testDischargeIsAvailable() {
        var h = harness(percent: 95)
        let result = h.command(.startDischarge)
        XCTAssertTrue(result.ok, result.message ?? "")
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .discharging)
        XCTAssertFalse(d.adapterEnabled)
    }

    func testCalibrationIsAvailable() {
        var h = harness(percent: 50)
        XCTAssertTrue(h.command(.startCalibration).ok)
        XCTAssertEqual(h.evaluate().mode, .calibrating)
    }

    func testChangingTheLimitMovesTheBand() {
        var h = harness(percent: 70)
        XCTAssertTrue(h.evaluate().adapterEnabled)
        h.command(.setLimit, value: 70)
        let d = h.evaluate()
        XCTAssertEqual(d.mode, .limitReached)
        XCTAssertFalse(d.adapterEnabled)
    }

    // MARK: Plug-signal trust

    /// macOS reports "unplugged" while the input is cut; that must not look like an unplug.
    func testAdapterCutIsNotMistakenForAnUnplug() {
        var h = harness(percent: 85)
        h.reportsUnpluggedWhileAdapterDisabled = true
        h.evaluate()
        let d = h.advance(10)
        XCTAssertNotEqual(d.mode, .onBattery)
        XCTAssertFalse(d.adapterEnabled)
    }

    // MARK: Normal Macs are unaffected

    func testMacsWithAChargingKeyStillInhibitChargingInsteadOfCuttingTheAdapter() {
        var h = Harness(limit: 80, percent: 85, pluggedIn: true, capabilities: .full)
        assertHardware(h.evaluate(), charging: false, adapter: true)
    }
}
