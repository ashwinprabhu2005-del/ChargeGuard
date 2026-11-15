import XCTest
import ChargeGuardShared
@testable import BatteryKit

/// Read-only plausibility checks against the real hardware running the tests.
/// Skipped on Macs without a battery.
final class LiveBatteryTests: XCTestCase {

    private func liveSnapshot() throws -> BatterySnapshot {
        let s = BatteryReader.snapshot()
        try XCTSkipUnless(s.hasBattery, "No battery in this Mac")
        return s
    }

    func testSnapshotValuesArePlausible() throws {
        let s = try liveSnapshot()
        XCTAssertTrue((0...100).contains(s.percent), "percent \(s.percent)")
        XCTAssertTrue((0...100).contains(s.hardwarePercent), "hardware percent \(s.hardwarePercent)")
        XCTAssertGreaterThan(s.designCapacitymAh, 0)
        XCTAssertGreaterThan(s.maxCapacitymAh, 0)
        XCTAssertTrue((5...70).contains(s.temperatureC), "temperature \(s.temperatureC) °C")
        XCTAssertTrue((5...30).contains(s.voltageV), "voltage \(s.voltageV) V")
        XCTAssertLessThan(abs(s.amperageA), 20, "current \(s.amperageA) A — sign conversion broken?")
        XCTAssertTrue((30...150).contains(s.healthPercent), "health \(s.healthPercent) %")
        XCTAssertGreaterThanOrEqual(s.cycleCount, 0)
        XCTAssertGreaterThan(s.designCycleCount, 0)
        // Cell voltages are optional: macOS 27 no longer publishes them.
        for mv in s.cellVoltagesmV { XCTAssertTrue((2500...4600).contains(mv), "cell \(mv) mV") }
        if let t = s.timeToEmptyMinutes { XCTAssertTrue((1..<65535).contains(t)) }
        if let t = s.timeToFullMinutes { XCTAssertTrue((1..<65535).contains(t)) }
        if let w = s.systemPowerW { XCTAssertTrue((0...300).contains(w), "system \(w) W") }
        if s.externalConnected { XCTAssertTrue(s.adapterPhysicallyConnected) }
        // The condition string is optional: macOS 27 no longer publishes it in the registry.
        if ProcessInfo.processInfo.isLowPowerModeEnabled { XCTAssertTrue(s.lowPowerModeEnabled) }
    }

    func testCurrentSignMatchesChargingState() throws {
        let s = try liveSnapshot()
        if !s.externalConnected && !s.adapterPhysicallyConnected {
            XCTAssertLessThanOrEqual(s.amperageA, 0.05, "On battery the battery must be discharging")
        }
        if s.isCharging { XCTAssertGreaterThan(s.amperageA, 0) }
    }

    func testRawPropertiesContainGaugeData() throws {
        _ = try liveSnapshot()
        let raw = BatteryReader.rawProperties()
        // macOS 27 moved the raw capacity fields from the registry root into `BatteryData`.
        let data = raw["BatteryData"] as? [String: Any] ?? [:]
        XCTAssertNotNil(raw["DesignCapacity"] ?? data["DesignCapacity"])
        XCTAssertNotNil(raw["AppleRawMaxCapacity"] ?? data["AppleRawMaxCapacity"])
        XCTAssertNotNil(raw["BatteryData"])
    }

    func testPrintSnapshotJSON() throws {
        let s = try liveSnapshot()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let json = String(decoding: try encoder.encode(s), as: UTF8.self)
        print("LIVE-SNAPSHOT-JSON-BEGIN\n\(json)\nLIVE-SNAPSHOT-JSON-END")
    }

    func testEnergyAppsSmoke() async throws {
        let apps = await EnergyMonitor.topEnergyApps(threshold: 0, limit: 5)
        XCTAssertLessThanOrEqual(apps.count, 5)
        XCTAssertEqual(apps.map(\.energyImpact), apps.map(\.energyImpact).sorted(by: >))
        XCTAssertTrue(apps.allSatisfy { !$0.name.isEmpty && $0.pid > 0 })
        print("LIVE-ENERGY-APPS", apps.map { "\($0.name)(\($0.pid))=\($0.energyImpact)" })
    }
}
