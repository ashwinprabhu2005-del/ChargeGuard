import XCTest
import ChargeGuardShared

final class BypassConfigTests: XCTestCase {
    func testBypassIsOffByDefault() {
        XCTAssertFalse(ChargeConfig().bypassMode)
        XCTAssertFalse(ChargeConfig().bypassActive)
    }

    func testRoundTripAndOldFiles() throws {
        var c = ChargeConfig()
        c.bypassMode = true
        let decoded = try JSONDecoder().decode(ChargeConfig.self, from: JSONEncoder().encode(c))
        XCTAssertTrue(decoded.bypassMode)
        let old = try JSONDecoder().decode(ChargeConfig.self, from: Data(#"{"chargeLimit": 70}"#.utf8))
        XCTAssertFalse(old.bypassMode, "config files from before bypass still load")
        XCTAssertEqual(old.chargeLimit, 70)
        XCTAssertTrue(c.validated().bypassMode)
    }

    /// The helper sets macOS's limit, so any limit below 100% can be held (Settings only offers 80–95%).
    func testBypassIsActiveForAnyLimitBelow100() {
        var c = ChargeConfig()
        c.bypassMode = true
        for limit in [20, 50, 60, 79, 80, 85, 99] {
            c.chargeLimit = limit
            XCTAssertTrue(c.bypassActive, "\(limit)%")
        }
        c.chargeLimit = 100
        XCTAssertFalse(c.bypassActive, "no limit: nothing to hold")
    }

    func testBypassNeedsTheSwitchesOn() {
        var c = ChargeConfig()
        c.chargeLimit = 60
        XCTAssertFalse(c.bypassActive, "bypass off")
        c.bypassMode = true
        XCTAssertTrue(c.bypassActive)
        c.controlEnabled = false
        XCTAssertFalse(c.bypassActive, "charge control off: macOS manages charging")
    }

    func testMacOSLimitStatusRoundTripAndOldHelpers() throws {
        var status = HelperStatus()
        status.macOSLimit = MacOSLimitStatus(supported: true, wanted: 60, active: [60, 60], verified: true,
                                             managed: true, originalLimit: 100)
        let decoded = try JSONDecoder().decode(HelperStatus.self, from: JSONEncoder().encode(status))
        XCTAssertEqual(decoded.macOSLimit, status.macOSLimit)

        // The newest field is optional on the wire.
        let partial = try JSONDecoder().decode(MacOSLimitStatus.self, from: Data(#"{"supported": true, "wanted": 60}"#.utf8))
        XCTAssertEqual(partial, MacOSLimitStatus(supported: true, wanted: 60))
        XCTAssertFalse(partial.waitingForCharger)

        // A helper from before 1.3.0 has no such field.
        let encoder = JSONEncoder()
        var object = try JSONSerialization.jsonObject(with: encoder.encode(HelperStatus())) as! [String: Any]
        object.removeValue(forKey: "macOSLimit")
        let old = try JSONDecoder().decode(HelperStatus.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(old.macOSLimit)
    }

    /// Older config files have no such key; the setting is off unless the user turns it on.
    func testSkippingMacOSsFullChargesIsOffByDefaultAndNeedsAnEnforcedLimit() throws {
        let old = try JSONDecoder().decode(ChargeConfig.self, from: Data(#"{"chargeLimit":60}"#.utf8))
        XCTAssertFalse(old.skipMacOSFullCharges)
        var c = old
        c.skipMacOSFullCharges = true
        XCTAssertTrue(c.skipsMacOSFullCharges)
        c.controlEnabled = false
        XCTAssertFalse(c.skipsMacOSFullCharges)
        c.controlEnabled = true
        c.chargeLimit = 100
        XCTAssertFalse(c.skipsMacOSFullCharges)
        let again = try JSONDecoder().decode(ChargeConfig.self, from: JSONEncoder().encode(c))
        XCTAssertTrue(again.skipMacOSFullCharges)
    }
}
