import XCTest
import ChargeGuardShared
@testable import ChargeGuardUI

final class FullChargeCardTests: XCTestCase {
    private func config(skip: Bool, limit: Int = 60) -> ChargeConfig {
        var c = ChargeConfig()
        c.chargeLimit = limit
        c.skipMacOSFullCharges = skip
        return c
    }

    private func subtitle(_ skip: Bool, limit: Int = 60, _ status: FullChargeSkipStatus?) -> String {
        ChargeControlFullChargeCard.subtitle(config: config(skip: skip, limit: limit), status: status)
    }

    func testItSaysWhatIsInForceAndWhenARestartIsNeeded() {
        XCTAssertTrue(subtitle(false, FullChargeSkipStatus()).contains("Stop macOS charging"))
        XCTAssertEqual(subtitle(true, FullChargeSkipStatus(stored: false)), "One moment…")
        XCTAssertTrue(subtitle(true, FullChargeSkipStatus(stored: true, needsRestart: true)).contains("Restart your Mac"))
        XCTAssertTrue(subtitle(true, FullChargeSkipStatus(stored: true)).contains("no longer"))
        XCTAssertTrue(subtitle(false, FullChargeSkipStatus(stored: false, needsRestart: true)).contains("to undo it"))
        XCTAssertTrue(subtitle(true, limit: 100, FullChargeSkipStatus()).contains("limit below 100%"))
        XCTAssertTrue(subtitle(true, nil).contains("Update the helper"))
    }
}
