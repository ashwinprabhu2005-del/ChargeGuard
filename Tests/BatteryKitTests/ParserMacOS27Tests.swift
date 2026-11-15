import XCTest
@testable import BatteryKit

/// macOS 27 moved the raw capacity fields from the registry root into `BatteryData`.
final class ParserMacOS27Tests: XCTestCase {
    func testCapacityFieldsAreReadFromBatteryData() throws {
        let registry: [String: Any] = [
            "BatteryInstalled": true, "CurrentCapacity": 61, "MaxCapacity": 100, "CycleCount": 127,
            "Voltage": 12_100, "Amperage": 2_900, "ExternalConnected": true, "IsCharging": true,
            "BatteryData": ["AppleRawCurrentCapacity": 3811, "AppleRawMaxCapacity": 6270,
                            "DesignCapacity": 6249, "NominalChargeCapacity": 6422],
        ]
        let s = BatterySnapshotParser.parse(registry: registry, powerSources: .init(), sensors: nil, lowPowerMode: false,
                                            system: .init(), timestamp: Date())
        XCTAssertEqual(s.maxCapacitymAh, 6270)
        XCTAssertEqual(s.designCapacitymAh, 6249)
        XCTAssertEqual(s.currentCapacitymAh, 3811)
        XCTAssertEqual(s.healthPercent, 100.3, accuracy: 0.05)
        XCTAssertEqual(s.hardwarePercent, 60.8, accuracy: 0.05)
    }
}
