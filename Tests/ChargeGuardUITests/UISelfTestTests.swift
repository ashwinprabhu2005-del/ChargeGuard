import XCTest
import ChargeGuardShared
@testable import ChargeGuardUI

/// Runs the app-side logic checks (config sync, time estimates, privileged-command building,
/// …) that `ui-snapshots --selftest` also runs, so `swift test` covers them.
@MainActor
final class UISelfTestTests: XCTestCase {
    func testUISelfTestPasses() {
        let failures = UISelfTest.run()
        XCTAssertEqual(failures, [], failures.joined(separator: "\n"))
    }

    func testMacOSChargeLimitNoteOnlyBelowFull() {
        let model = AppModel.preview(mode: .limitReached, percent: 80, limit: 80)
        XCTAssertNil(model.systemChargeLimitBelowFull, "unknown macOS limit: no note")
        model.helperStatus?.reading?.systemChargeLimit = 100
        XCTAssertNil(model.systemChargeLimitBelowFull)
        model.helperStatus?.reading?.systemChargeLimit = 80
        XCTAssertEqual(model.systemChargeLimitBelowFull, 80)
        model.helperStatus = nil
        XCTAssertNil(model.systemChargeLimitBelowFull, "no helper, no reading")
    }

    func testUnsupportedReasonPrefersTheHelpersExplanation() {
        let model = AppModel.preview()
        model.capabilities = HardwareCapabilities(chargingScheme: .none, adapterScheme: .none, hasMagSafeLED: false,
                                                  isAppleSilicon: true, canWrite: true, modelIdentifier: "Mac17,2",
                                                  unsupportedReason: "Charge limiting is blocked by this macOS/firmware version (CHTE is an empty placeholder)")
        XCTAssertTrue(model.chargeLimitingUnavailableReason.contains("empty placeholder"))
        model.capabilities.unsupportedReason = nil
        XCTAssertTrue(model.chargeLimitingUnavailableReason.contains("No supported charging keys"))
    }
}
