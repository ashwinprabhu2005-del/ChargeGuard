import XCTest
import ChargeGuardShared
@testable import BatteryKit

final class BatterySnapshotParserTests: XCTestCase {

    private var sample: [String: Any] = [:]
    private let fixedDate = Date(timeIntervalSince1970: 1_794_235_424)

    override func setUpWithError() throws {
        sample = try SampleRegistry.load()
    }

    private func parse(_ registry: [String: Any]?, powerSources: PowerSourcesInfo = .empty,
                       sensors: SMCSensorValues? = nil, lowPowerMode: Bool = false) -> BatterySnapshot {
        BatterySnapshotParser.parse(registry: registry, powerSources: powerSources, sensors: sensors,
                                    lowPowerMode: lowPowerMode, timestamp: fixedDate)
    }

    /// The sample with an adapter attached and charging at +2.1 A.
    private func chargingSample() -> [String: Any] {
        var r = sample
        r["ExternalConnected"] = true
        r["AppleRawExternalConnected"] = true
        r["IsCharging"] = true
        r["Amperage"] = 2100
        r["InstantAmperage"] = 2150
        r["AvgTimeToFull"] = 42
        r["AvgTimeToEmpty"] = 65535
        r["TimeRemaining"] = 42
        r["AdapterDetails"] = [
            "Watts": 96, "Name": "96W USB-C Power Adapter", "Manufacturer": "Apple Inc.",
            "AdapterVoltage": 20000, "Current": 4800, "FamilyCode": UInt64(0xE000_400A),
            "IsWireless": false, "Description": "pd charger",
        ] as [String: Any]
        var telemetry = r["PowerTelemetryData"] as? [String: Any] ?? [:]
        telemetry["SystemPowerIn"] = 38200
        telemetry["SystemLoad"] = 11400
        telemetry["SystemVoltageIn"] = 20000
        telemetry["BatteryPower"] = 25500
        r["PowerTelemetryData"] = telemetry
        return r
    }

    // MARK: Sample plist (on battery)

    func testSampleCapacitiesAndPercentages() {
        let s = parse(sample)
        XCTAssertTrue(s.hasBattery)
        XCTAssertEqual(s.percent, 73)
        XCTAssertEqual(s.currentCapacitymAh, 4358)
        XCTAssertEqual(s.maxCapacitymAh, 6283)
        XCTAssertEqual(s.designCapacitymAh, 6249)
        XCTAssertEqual(s.nominalCapacitymAh, 6435)
        // 4358 / 6283 = 69.36 %
        XCTAssertEqual(s.hardwarePercent, 69.4)
        // 6283 / 6249 = 100.54 % (not clamped)
        XCTAssertEqual(s.healthPercent, 100.5)
    }

    func testNominalCapacityIncludesPackReserve() throws {
        // Documents why health uses AppleRawMaxCapacity: Nominal = RawMax + PackReserve.
        let nominal = try XCTUnwrap(sample["NominalChargeCapacity"] as? Int)
        let rawMax = try XCTUnwrap(sample["AppleRawMaxCapacity"] as? Int)
        let reserve = try XCTUnwrap(sample["PackReserve"] as? Int)
        XCTAssertEqual(nominal, rawMax + reserve)
    }

    func testSampleElectricalValues() {
        let s = parse(sample)
        XCTAssertEqual(s.voltageV, 12.134, accuracy: 0.0001)
        XCTAssertEqual(s.amperageA, -0.412, accuracy: 0.0001)
        XCTAssertEqual(s.batteryPowerW, 12.134 * -0.412, accuracy: 0.0001)
        XCTAssertEqual(s.temperatureC, 30.46, accuracy: 0.0001)
        XCTAssertEqual(s.cellVoltagesmV, [4043, 4046, 4044])
    }

    func testSampleIsOnBattery() {
        let s = parse(sample)
        XCTAssertFalse(s.isCharging)
        XCTAssertFalse(s.fullyCharged)
        XCTAssertFalse(s.externalConnected)
        XCTAssertFalse(s.adapterPhysicallyConnected, "AdapterDetails = {FamilyCode = 0} means nothing attached")
        XCTAssertNil(s.adapter)
        XCTAssertNil(s.adapterPowerInW)
        XCTAssertFalse(s.reading.pluggedIn)
        XCTAssertEqual(s.timeToEmptyMinutes, 541)
        XCTAssertNil(s.timeToFullMinutes, "AvgTimeToFull is 65535 (unknown) and not charging")
        // PowerTelemetryData.SystemLoad = 4999 mW
        XCTAssertEqual(try XCTUnwrap(s.systemPowerW), 4.999, accuracy: 0.0001)
    }

    func testSampleIdentityAndLifetime() {
        let s = parse(sample)
        XCTAssertEqual(s.cycleCount, 125)
        XCTAssertEqual(s.designCycleCount, 1000)
        XCTAssertEqual(s.serial, "F5DHL0000CH0000VD6")
        XCTAssertEqual(s.deviceName, "bq40z651")
        XCTAssertNil(s.healthCondition, "No IOPowerSources data given")
        XCTAssertEqual(s.timestamp, fixedDate)
        XCTAssertFalse(s.lowPowerModeEnabled)
    }

    func testReadingDerivedFromSnapshot() {
        let reading = parse(sample).reading
        XCTAssertEqual(reading.percent, 73)
        XCTAssertEqual(reading.hardwarePercent, 69)
        XCTAssertEqual(reading.temperatureC, 30.46, accuracy: 0.0001)
        XCTAssertEqual(reading.effectivePercent(useHardware: true), 69)
    }

    func testSnapshotIsCodable() throws {
        let s = parse(chargingSample())
        let data = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(BatterySnapshot.self, from: data), s)
    }

    // MARK: Signed conversions

    func testAmperageAsUnsigned64BitTwosComplement() {
        // How `ioreg` / some serializers present −412 mA.
        let encodings: [Any] = [UInt64(18_446_744_073_709_551_204),
                                NSNumber(value: UInt64(18_446_744_073_709_551_204)),
                                "18446744073709551204"]
        for encoded in encodings {
            var r = sample
            r["Amperage"] = encoded
            XCTAssertEqual(parse(r).amperageA, -0.412, accuracy: 0.0001, "\(type(of: encoded))")
        }
    }

    func testAmperageAs32BitTwosComplement() {
        var r = sample
        r["Amperage"] = UInt64(4_294_966_884)  // 0xFFFFFE64 = −412 as Int32
        XCTAssertEqual(parse(r).amperageA, -0.412, accuracy: 0.0001)
    }

    func testInstantAmperageFallback() {
        var r = sample
        r["Amperage"] = nil
        r["InstantAmperage"] = UInt64(bitPattern: -1500)
        XCTAssertEqual(parse(r).amperageA, -1.5, accuracy: 0.0001)
    }

    // MARK: Time estimates

    func testUnknownTimesBecomeNil() {
        var r = sample
        r["AvgTimeToEmpty"] = 65535
        r["TimeRemaining"] = 65535
        XCTAssertNil(parse(r).timeToEmptyMinutes)
    }

    func testTimeRemainingFallback() {
        var r = sample
        r["AvgTimeToEmpty"] = 65535
        r["TimeRemaining"] = 300
        XCTAssertEqual(parse(r).timeToEmptyMinutes, 300)
    }

    func testPowerSourceEstimatePreferred() {
        let ps = PowerSourcesInfo(internalBattery: ["Time to Empty": 417, "Time to Full Charge": 0])
        XCTAssertEqual(parse(sample, powerSources: ps).timeToEmptyMinutes, 417)
    }

    func testPowerSourceStillCalculatingFallsBackToGauge() {
        let ps = PowerSourcesInfo(internalBattery: ["Time to Empty": -1])
        XCTAssertEqual(parse(sample, powerSources: ps).timeToEmptyMinutes, 541)
    }

    func testNoTimeToEmptyWhileOnAdapterAndIdle() {
        var r = chargingSample()
        r["IsCharging"] = false
        r["Amperage"] = UInt64(bitPattern: -3)  // holding at the limit
        r["AvgTimeToEmpty"] = 9000
        let s = parse(r)
        XCTAssertNil(s.timeToEmptyMinutes)
        XCTAssertNil(s.timeToFullMinutes)
    }

    // MARK: Adapter / charging

    func testChargingWithAdapter() throws {
        let s = parse(chargingSample())
        XCTAssertTrue(s.isCharging)
        XCTAssertTrue(s.externalConnected)
        XCTAssertTrue(s.adapterPhysicallyConnected)
        XCTAssertEqual(s.amperageA, 2.1, accuracy: 0.0001)
        XCTAssertGreaterThan(s.batteryPowerW, 0)
        XCTAssertEqual(s.timeToFullMinutes, 42)
        XCTAssertNil(s.timeToEmptyMinutes)
        XCTAssertEqual(try XCTUnwrap(s.adapterPowerInW), 38.2, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(s.systemPowerW), 11.4, accuracy: 0.0001)

        let adapter = try XCTUnwrap(s.adapter)
        XCTAssertEqual(adapter.watts, 96)
        XCTAssertEqual(adapter.name, "96W USB-C Power Adapter")
        XCTAssertEqual(adapter.manufacturer, "Apple Inc.")
        XCTAssertEqual(try XCTUnwrap(adapter.voltageV), 20, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(adapter.currentA), 4.8, accuracy: 0.0001)
        XCTAssertEqual(adapter.familyCode, Int(Int32(bitPattern: 0xE000_400A)))
        XCTAssertEqual(adapter.isWireless, false)
    }

    func testAdapterVoltageKeyVariant() throws {
        var r = chargingSample()
        var details = try XCTUnwrap(r["AdapterDetails"] as? [String: Any])
        details["AdapterVoltage"] = nil
        details["Voltage"] = 15000
        details["Name"] = nil
        r["AdapterDetails"] = details
        let adapter = try XCTUnwrap(parse(r).adapter)
        XCTAssertEqual(try XCTUnwrap(adapter.voltageV), 15, accuracy: 0.0001)
        XCTAssertNil(adapter.name, "macOS's \"pd charger\" is not a name")
    }

    /// Any charger: a third-party USB-C one has a wattage and no name, and a source that says
    /// nothing but its family is still an adapter.
    func testChargersWithoutANameAreStillAdapters() throws {
        var r = chargingSample()
        r["AdapterDetails"] = ["Watts": 65, "Description": "pd charger", "FamilyCode": -536_854_518]
        var s = parse(r)
        XCTAssertEqual(s.adapter?.watts, 65)
        XCTAssertNil(s.adapter?.name)
        XCTAssertTrue(s.adapterPhysicallyConnected)
        XCTAssertEqual(s.reading.adapterWatts, 65)

        r["AdapterDetails"] = ["FamilyCode": -536_854_518, "Description": "usb host"]
        s = parse(r)
        XCTAssertNotNil(s.adapter)
        XCTAssertNil(s.adapter?.watts)
        XCTAssertNil(s.reading.adapterWatts)
        XCTAssertTrue(s.reading.pluggedIn)
    }

    /// The control rules see what the battery and the charger are doing.
    func testReadingCarriesThePowerFlow() throws {
        let s = parse(chargingSample())
        XCTAssertEqual(try XCTUnwrap(s.reading.batteryPowerW), s.batteryPowerW, accuracy: 0.0001)
        XCTAssertEqual(s.reading.adapterPowerInW, s.adapterPowerInW)
        XCTAssertNil(parse([:]).reading.batteryPowerW, "no battery, no battery power")
    }

    func testAdapterFromPowerSourcesWhenRegistryEmpty() throws {
        var r = sample
        r["ExternalConnected"] = true
        let ps = PowerSourcesInfo(adapterDetails: ["Watts": 70, "FamilyCode": -536_854_518])
        let s = parse(r, powerSources: ps)
        XCTAssertEqual(s.adapter?.watts, 70)
        XCTAssertEqual(s.adapter?.familyCode, -536_854_518)
    }

    func testAdapterFromRawDetailsUsesBestIndex() throws {
        var r = sample
        r["AppleRawAdapterDetails"] = [["FamilyCode": 0], ["Watts": 140, "Name": "140W"]] as [[String: Any]]
        r["BestAdapterIndex"] = 1
        let s = parse(r)
        XCTAssertEqual(s.adapter?.watts, 140)
        XCTAssertTrue(s.adapterPhysicallyConnected)
    }

    // MARK: Forced discharge (CHIE = 0x08): physical-connection heuristics

    func testForcedDischargeKeepsAdapterPhysicallyConnected() {
        // Input disabled: macOS reports battery power, but the adapter description remains.
        var r = chargingSample()
        r["ExternalConnected"] = false
        r["AppleRawExternalConnected"] = false
        r["IsCharging"] = false
        r["Amperage"] = UInt64(bitPattern: -1800)
        var telemetry = r["PowerTelemetryData"] as? [String: Any] ?? [:]
        telemetry["SystemPowerIn"] = 0
        r["PowerTelemetryData"] = telemetry
        let s = parse(r)
        XCTAssertFalse(s.externalConnected)
        XCTAssertTrue(s.adapterPhysicallyConnected)
        XCTAssertTrue(s.reading.pluggedIn)
        XCTAssertEqual(s.adapterPowerInW, 0, "Adapter attached but not supplying")
        XCTAssertNotNil(s.timeToEmptyMinutes)
    }

    func testSMCActivePortAloneMarksAdapterConnected() {
        let s = parse(sample, sensors: SMCSensorValues(activeAdapterPort: 1, adapterInputDisabled: true))
        XCTAssertTrue(s.adapterPhysicallyConnected)
    }

    func testSMCInputVoltageAloneMarksAdapterConnected() {
        let s = parse(sample, sensors: SMCSensorValues(adapterInputVoltageV: 20.1))
        XCTAssertTrue(s.adapterPhysicallyConnected)
    }

    func testSMCValuesSeenOnBatteryDoNotMarkAdapterConnected() {
        // Values read on battery on the M5: AC-W = −1, VD0R ≈ 0.04 V, PDTR ≈ 0.0004 W.
        let sensors = SMCSensorValues(batteryTemperatureC: 31.6, systemPowerW: 4.35, adapterPowerInW: 0.00045,
                                      activeAdapterPort: -1, adapterInputVoltageV: 0.04, adapterInputDisabled: false)
        let s = parse(sample, sensors: sensors)
        XCTAssertFalse(s.adapterPhysicallyConnected)
        XCTAssertNil(s.adapterPowerInW)
    }

    /// Seen on a Mac17,2: for about a minute after the cable was pulled the registry's telemetry
    /// still showed 5 W coming in, so ChargeGuard said the adapter was connected.
    func testTelemetryLaggingBehindAPulledCableIsNotAnAdapter() {
        var r = sample
        r["ExternalConnected"] = false
        r["AppleRawExternalConnected"] = false
        r["AdapterDetails"] = ["FamilyCode": 0]
        var telemetry = r["PowerTelemetryData"] as? [String: Any] ?? [:]
        telemetry["SystemPowerIn"] = 5300
        telemetry["SystemVoltageIn"] = 19900
        r["PowerTelemetryData"] = telemetry
        let live = SMCSensorValues(adapterPowerInW: 0.0004, activeAdapterPort: -1, adapterInputVoltageV: 0.04,
                                   adapterInputDisabled: false)
        let s = parse(r, sensors: live)
        XCTAssertFalse(s.adapterPhysicallyConnected)
        XCTAssertFalse(s.reading.pluggedIn)
        XCTAssertNil(s.adapterPowerInW)
        // Without live sensors the telemetry is the only evidence there is.
        XCTAssertTrue(parse(r).adapterPhysicallyConnected)
        XCTAssertTrue(parse(r, sensors: SMCSensorValues(batteryTemperatureC: 30)).adapterPhysicallyConnected)
    }

    /// macOS bringing the battery down to its limit: the cable is in, nothing is drawn from it.
    func testMacOSRunningOnTheBatteryWithTheCableInStaysPluggedIn() {
        var r = chargingSample()
        r["IsCharging"] = false
        r["Amperage"] = UInt64(bitPattern: -407)
        var telemetry = r["PowerTelemetryData"] as? [String: Any] ?? [:]
        telemetry["SystemPowerIn"] = 0
        telemetry["SystemVoltageIn"] = 0
        r["PowerTelemetryData"] = telemetry
        let s = parse(r, sensors: SMCSensorValues(adapterPowerInW: 0.43, activeAdapterPort: 3,
                                                  adapterInputVoltageV: 19.99, adapterInputDisabled: false))
        XCTAssertTrue(s.adapterPhysicallyConnected)
        XCTAssertTrue(s.externalConnected)
        XCTAssertEqual(s.adapterPowerInW, 0)
    }

    /// AC-W == 0 is not known to mean "attached" (batt only counts > 0). On a model where 0
    /// means "nothing attached", counting it would pin the plug state to "plugged in".
    func testActivePortZeroDoesNotMarkAdapterConnected() {
        let s = parse(sample, sensors: SMCSensorValues(activeAdapterPort: 0))
        XCTAssertFalse(s.adapterPhysicallyConnected)
        XCTAssertFalse(s.reading.pluggedIn)
    }

    func testActivePortAsSeenWithTheAdapterAttached() {
        // The M5 reads AC-W = 2 with the MagSafe adapter attached.
        XCTAssertTrue(parse(sample, sensors: SMCSensorValues(activeAdapterPort: 2)).adapterPhysicallyConnected)
    }

    // MARK: Live adapter-input state, lid, macOS Charge Limit

    func testLiveAdapterInputStateIsPassedToTheReading() {
        let disabled = parse(chargingSample(), sensors: SMCSensorValues(adapterInputDisabled: true))
        XCTAssertEqual(disabled.adapterInputDisabled, true)
        XCTAssertEqual(disabled.reading.adapterInputDisabled, true)
        XCTAssertEqual(parse(sample, sensors: SMCSensorValues(adapterInputDisabled: false)).reading.adapterInputDisabled, false)
        XCTAssertNil(parse(sample).reading.adapterInputDisabled, "unknown without SMC values")
    }

    func testSystemStateIsPassedToTheReading() {
        let s = BatterySnapshotParser.parse(registry: sample, system: SystemPowerState(lidClosed: true, chargeLimit: 80),
                                            timestamp: fixedDate)
        XCTAssertEqual(s.lidClosed, true)
        XCTAssertEqual(s.systemChargeLimit, 80)
        XCTAssertEqual(s.reading.lidClosed, true)
        XCTAssertEqual(s.reading.systemChargeLimit, 80)

        let unknown = parse(sample)
        XCTAssertNil(unknown.reading.lidClosed)
        XCTAssertNil(unknown.reading.systemChargeLimit)
    }

    func testTheChargeToFullOverrideIsPassedToTheReading() {
        let state = SystemPowerState(lidClosed: false, chargeLimit: 55, chargingToFull: true)
        let s = BatterySnapshotParser.parse(registry: sample, system: state, timestamp: fixedDate)
        XCTAssertEqual(s.macOSChargingToFull, true)
        XCTAssertEqual(s.reading.macOSChargingToFull, true)
        XCTAssertNil(parse(sample).reading.macOSChargingToFull, "unknown without system state")
    }

    /// Readings from a helper older than 1.3.6 have no such field and still decode.
    func testAReadingWithoutTheOverrideFieldDecodes() throws {
        let encoded = try JSONEncoder().encode(parse(sample).reading)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["macOSChargingToFull"] = nil
        let decoded = try JSONDecoder().decode(BatteryReading.self,
                                               from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.macOSChargingToFull)
    }

    func testSystemStateIsKeptWithoutABattery() {
        let s = BatterySnapshotParser.parse(registry: nil, system: SystemPowerState(lidClosed: false, chargeLimit: 100),
                                            timestamp: fixedDate)
        XCTAssertFalse(s.hasBattery)
        XCTAssertEqual(s.lidClosed, false)
        XCTAssertEqual(s.systemChargeLimit, 100)
    }

    // MARK: SMC fallbacks

    func testSMCFallbacksWhenRegistryLacksValues() throws {
        var r = sample
        r["Temperature"] = nil
        r["PowerTelemetryData"] = nil
        r["BatteryData"] = nil
        let s = parse(r, sensors: SMCSensorValues(batteryTemperatureC: 31.6, systemPowerW: 4.35))
        XCTAssertEqual(s.temperatureC, 31.6, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(s.systemPowerW), 4.35, accuracy: 0.0001)
        XCTAssertEqual(s.cellVoltagesmV, [])
    }

    func testGaugeSystemPowerFallback() throws {
        var r = sample
        r["PowerTelemetryData"] = nil
        // BatteryData.SystemPower = 4.9997 W in the sample.
        XCTAssertEqual(try XCTUnwrap(parse(r).systemPowerW), 4.9997, accuracy: 0.001)
    }

    func testAdapterPowerFallsBackToSMC() throws {
        var r = chargingSample()
        var telemetry = try XCTUnwrap(r["PowerTelemetryData"] as? [String: Any])
        telemetry["SystemPowerIn"] = nil
        r["PowerTelemetryData"] = telemetry
        let s = parse(r, sensors: SMCSensorValues(adapterPowerInW: 41.5))
        XCTAssertEqual(try XCTUnwrap(s.adapterPowerInW), 41.5, accuracy: 0.0001)
    }

    // MARK: Health condition / LPM

    func testHealthConditionMapping() {
        func condition(_ ps: [String: Any], _ registry: [String: Any] = [:]) -> String? {
            BatterySnapshotParser.healthCondition(powerSource: ps, registry: registry)
        }
        XCTAssertEqual(condition(["BatteryHealth": "Good", "BatteryHealthCondition": ""]), "Normal")
        XCTAssertEqual(condition(["BatteryHealth": "Poor"]), "Service Recommended")
        XCTAssertEqual(condition(["BatteryHealth": "Good", "BatteryHealthCondition": "Check Battery"]), "Service Recommended")
        XCTAssertEqual(condition(["BatteryHealthCondition": "Permanent Battery Failure"]), "Service Recommended")
        XCTAssertEqual(condition([:], ["PermanentFailureStatus": 4]), "Service Recommended")
        XCTAssertNil(condition([:], ["PermanentFailureStatus": 0]))
    }

    func testHealthConditionFromPowerSources() {
        let ps = PowerSourcesInfo(internalBattery: ["BatteryHealth": "Good", "BatteryHealthCondition": ""])
        XCTAssertEqual(parse(sample, powerSources: ps).healthCondition, "Normal")
    }

    func testLowPowerMode() {
        XCTAssertTrue(parse(sample, lowPowerMode: true).lowPowerModeEnabled)
        XCTAssertTrue(parse(sample, powerSources: PowerSourcesInfo(internalBattery: ["LPM Active": 1])).lowPowerModeEnabled)
        XCTAssertFalse(parse(sample, powerSources: PowerSourcesInfo(internalBattery: ["LPM Active": 0])).lowPowerModeEnabled)
    }

    // MARK: No battery / edge cases

    func testNoBatteryOnDesktop() {
        let s = parse(nil, powerSources: PowerSourcesInfo(providingSourceType: "AC Power"))
        XCTAssertFalse(s.hasBattery)
        XCTAssertTrue(s.externalConnected)
        XCTAssertTrue(s.adapterPhysicallyConnected)
        XCTAssertEqual(s.percent, 0)
    }

    func testBatteryNotInstalled() {
        var r = sample
        r["BatteryInstalled"] = false
        XCTAssertFalse(parse(r).hasBattery)
        XCTAssertFalse(parse([:]).hasBattery)
    }

    func testPercentHelpers() {
        // Intel-style registry: both values in mAh.
        XCTAssertEqual(BatterySnapshotParser.uiPercent(current: 4358, max: 6283), 69)
        XCTAssertEqual(BatterySnapshotParser.uiPercent(current: 73, max: 100), 73)
        XCTAssertEqual(BatterySnapshotParser.uiPercent(current: 120, max: 100), 100)
        XCTAssertNil(BatterySnapshotParser.uiPercent(current: nil, max: 100))
        XCTAssertEqual(BatterySnapshotParser.hardwarePercent(rawCurrent: 6400, rawMax: 6283), 100)
        XCTAssertNil(BatterySnapshotParser.hardwarePercent(rawCurrent: 10, rawMax: 0))
        XCTAssertEqual(BatterySnapshotParser.healthPercent(rawMax: 5000, design: 0), 0)
        XCTAssertEqual(BatterySnapshotParser.healthPercent(rawMax: 4999, design: 6249), 80)
    }

    func testDesignCycleCountDefaultsWhenMissing() {
        var r = sample
        r["DesignCycleCount9C"] = nil
        XCTAssertEqual(parse(r).designCycleCount, 1000)
        XCTAssertEqual(parse(r, powerSources: PowerSourcesInfo(internalBattery: ["DesignCycleCount": 1200])).designCycleCount, 1200)
    }
}
