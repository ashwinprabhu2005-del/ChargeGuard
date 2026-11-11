import XCTest
import ChargeGuardShared

final class ControllerStateCodingTests: XCTestCase {
    func testEmptyObjectDecodesToDefaults() throws {
        XCTAssertEqual(try JSONDecoder().decode(ControllerState.self, from: Data("{}".utf8)), ControllerState())
    }

    func testRoundTripPreservesEveryField() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var s = ControllerState()
        s.topUpActive = true
        s.dischargeActive = true
        s.dischargeIsAutomatic = true
        s.calibration = CalibrationState(step: .holdAtFull, startedAt: t, stepStartedAt: t.addingTimeInterval(60),
                                         holdStartedAt: t.addingTimeInterval(120))
        s.lastCalibrationDate = t.addingTimeInterval(-86_400)
        s.sailingHold = true
        s.heatHold = true
        s.pauseChargingUntil = t.addingTimeInterval(1800)
        s.appliedChargingEnabled = false
        s.appliedAdapterEnabled = true
        s.appliedLED = .orangeBlinkSlow
        s.lastChargingToggleAt = t
        s.wasPluggedIn = true
        s.lastScheduleFire = [UUID().uuidString: t]
        s.appliedLowPowerMode = true
        s.lastMode = .sailing
        s.lastLimit = 75
        s.automaticDischargeSuppressed = true
        s.progressWatch = ProgressWatch(activity: "discharge", percent: 91, since: t, checkedAt: t.addingTimeInterval(60))

        let data = try IPCCodec.encoder.encode(s)
        XCTAssertEqual(try IPCCodec.decoder.decode(ControllerState.self, from: data), s)
    }

    func testOlderFileDecodesWithDefaultsForNewFields() throws {
        let json = #"{"topUpActive": true, "wasPluggedIn": true, "lastChargingToggleAt": 1800000000}"#
        let s = try IPCCodec.decoder.decode(ControllerState.self, from: Data(json.utf8))
        XCTAssertTrue(s.topUpActive)
        XCTAssertTrue(s.wasPluggedIn)
        XCTAssertEqual(s.lastChargingToggleAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(s.lastMode)
        XCTAssertNil(s.lastLimit)
        XCTAssertFalse(s.automaticDischargeSuppressed)
        XCTAssertNil(s.calibration)
        XCTAssertNil(s.progressWatch)
    }

    func testCorruptOptionalValuesAreDropped() throws {
        let json = #"{"calibration": {"step": "warpSpeed"}, "appliedLED": "purple", "lastMode": "teleporting", "dischargeActive": true}"#
        let s = try JSONDecoder().decode(ControllerState.self, from: Data(json.utf8))
        XCTAssertNil(s.calibration)
        XCTAssertNil(s.appliedLED)
        XCTAssertNil(s.lastMode)
        XCTAssertTrue(s.dischargeActive)
    }
}

final class CalibrationStepTests: XCTestCase {
    func testOrderIndexAndTitles() {
        XCTAssertEqual(CalibrationStep.allCases.map(\.index), [1, 2, 3, 4, 5])
        XCTAssertEqual(CalibrationStep.chargeToFull.next, .dischargeToLow)
        XCTAssertEqual(CalibrationStep.holdAtFull.next, .dischargeToLimit)
        XCTAssertNil(CalibrationStep.dischargeToLimit.next)
        XCTAssertEqual(CalibrationStep.dischargeToLow.title, "Discharge to 10%")
    }
}

final class HistorySampleTests: XCTestCase {
    func testCSVRoundTrip() throws {
        let sample = HistorySample(time: Date(timeIntervalSince1970: 1_800_000_000), percent: 78, hardwarePercent: 75.4,
                                   temperatureC: 31.2, batteryPowerW: -4.25, systemPowerW: 11.5, pluggedIn: true,
                                   mode: .limitReached)
        XCTAssertEqual(sample.csvLine, "1800000000,78,75.4,31.2,-4.25,11.50,1,limitReached")
        XCTAssertEqual(HistorySample(csvLine: sample.csvLine), sample)
    }

    func testCSVRoundTripWithMissingOptionals() throws {
        let sample = HistorySample(time: Date(timeIntervalSince1970: 1_700_000_000), percent: 12, hardwarePercent: 10,
                                   temperatureC: 28, batteryPowerW: 0, systemPowerW: nil, pluggedIn: false, mode: nil)
        XCTAssertEqual(sample.csvLine, "1700000000,12,10.0,28.0,0.00,,0,")
        XCTAssertEqual(HistorySample(csvLine: sample.csvLine), sample)
    }

    func testRejectsMalformedLines() {
        XCTAssertNil(HistorySample(csvLine: HistorySample.csvHeader))
        XCTAssertNil(HistorySample(csvLine: "1800000000,78,75.4"))
        XCTAssertNil(HistorySample(csvLine: ""))
        XCTAssertNil(HistorySample(csvLine: "x,78,75.4,31.2,-4.25,11.50,1,charging"))
    }

    func testHeaderMatchesTheLineLayout() {
        XCTAssertEqual(HistorySample.csvHeader.split(separator: ",").count, 8)
    }
}

final class LEDColorTests: XCTestCase {
    func testSMCValueRoundTrip() {
        for color in LEDColor.allCases {
            XCTAssertEqual(LEDColor(smcValue: color.smcValue), color, "\(color)")
        }
    }

    func testSMCValuesAreDistinct() {
        XCTAssertEqual(Set(LEDColor.allCases.map(\.smcValue)).count, LEDColor.allCases.count)
    }

    func testKnownValues() {
        XCTAssertEqual(LEDColor.system.smcValue, 0x00)
        XCTAssertEqual(LEDColor.off.smcValue, 0x01)
        XCTAssertEqual(LEDColor.green.smcValue, 0x03)
        XCTAssertEqual(LEDColor.orange.smcValue, 0x04)
    }

    func testUnknownValuesAreRejected() {
        for value: UInt8 in [0x02, 0x05, 0x08, 0xFF] {
            XCTAssertNil(LEDColor(smcValue: value), "\(value)")
        }
    }
}

final class BatteryModelTests: XCTestCase {
    func testEffectivePercent() {
        let r = BatteryReading(percent: 80, hardwarePercent: 77, pluggedIn: true, isCharging: false, fullyCharged: false,
                               temperatureC: 30, timestamp: Date())
        XCTAssertEqual(r.effectivePercent(useHardware: false), 80)
        XCTAssertEqual(r.effectivePercent(useHardware: true), 77)
    }

    func testSnapshotReadingUsesThePhysicalAdapterSignal() {
        var s = BatterySnapshot.preview(percent: 70, charging: false, plugged: true)
        s.externalConnected = false // adapter input disabled for a forced discharge
        s.adapterPhysicallyConnected = true
        s.hardwarePercent = 67.6
        let r = s.reading
        XCTAssertTrue(r.pluggedIn)
        XCTAssertEqual(r.hardwarePercent, 68)
    }

    func testCapabilities() {
        let full = HardwareCapabilities(chargingScheme: .chte, adapterScheme: .chie)
        XCTAssertTrue(full.supportsChargeLimit)
        XCTAssertTrue(full.supportsDischarge)
        let none = HardwareCapabilities()
        XCTAssertFalse(none.supportsChargeLimit)
        XCTAssertFalse(none.supportsDischarge)
        XCTAssertNil(none.unsupportedReason)
    }

    func testSnapshotReadingCarriesTheLiveSystemFacts() {
        var s = BatterySnapshot.preview(percent: 70)
        s.adapterInputDisabled = true
        s.lidClosed = true
        s.systemChargeLimit = 80
        let r = s.reading
        XCTAssertEqual(r.adapterInputDisabled, true)
        XCTAssertEqual(r.lidClosed, true)
        XCTAssertEqual(r.systemChargeLimit, 80)
    }

    /// The app and the helper can be different versions: status JSON without the new fields
    /// must still decode (they become "unknown").
    func testOlderReadingAndCapabilitiesJSONDecode() throws {
        let reading = #"{"percent": 70, "hardwarePercent": 68, "pluggedIn": true, "isCharging": false, "fullyCharged": false, "temperatureC": 30.5, "timestamp": 1800000000}"#
        let r = try IPCCodec.decoder.decode(BatteryReading.self, from: Data(reading.utf8))
        XCTAssertNil(r.adapterInputDisabled)
        XCTAssertNil(r.lidClosed)
        XCTAssertNil(r.systemChargeLimit)

        let caps = #"{"chargingScheme": "chte", "adapterScheme": "chie", "hasMagSafeLED": true, "isAppleSilicon": true, "canWrite": true, "modelIdentifier": "Mac17,2"}"#
        let c = try IPCCodec.decoder.decode(HardwareCapabilities.self, from: Data(caps.utf8))
        XCTAssertEqual(c.chargingScheme, .chte)
        XCTAssertNil(c.unsupportedReason)
    }

    func testNewFieldsRoundTrip() throws {
        let r = BatteryReading(percent: 70, hardwarePercent: 68, pluggedIn: true, isCharging: false, fullyCharged: false,
                               temperatureC: 30, timestamp: Date(timeIntervalSince1970: 1_800_000_000),
                               adapterInputDisabled: false, lidClosed: true, systemChargeLimit: 85)
        XCTAssertEqual(try IPCCodec.decoder.decode(BatteryReading.self, from: IPCCodec.encoder.encode(r)), r)
        let c = HardwareCapabilities(unsupportedReason: "blocked")
        XCTAssertEqual(try IPCCodec.decoder.decode(HardwareCapabilities.self, from: IPCCodec.encoder.encode(c)), c)
    }
}
