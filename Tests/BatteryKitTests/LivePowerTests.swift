import XCTest
@testable import BatteryKit

final class LivePowerTests: XCTestCase {
    func testDecodesUnitsAndSign() throws {
        let raw = ["B0AC": -393.0, "B0AV": 12868, "TB0T": 30.2, "PDTR": 0.44, "VD0R": 19.98, "ID0R": 0.021]
        let live = LivePower.decode { raw[$0] }
        XCTAssertEqual(try XCTUnwrap(live.batteryPowerW), -5.057, accuracy: 0.001)
        XCTAssertEqual(live.temperatureC, 30.2)
        XCTAssertEqual(live.adapterPowerW, 0.44)
        XCTAssertEqual(live.adapterVoltageV, 19.98)
        XCTAssertEqual(live.adapterCurrentA, 0.021)
    }

    func testMissingAndImplausibleValuesAreDropped() {
        let raw = ["B0AC": -393.0, "TB0T": 400, "PDTR": Double.nan]
        let live = LivePower.decode { raw[$0] }
        XCTAssertNil(live.batteryPowerW, "needs both current and voltage")
        XCTAssertNil(live.temperatureC)
        XCTAssertNil(live.adapterPowerW)
    }
}
