import XCTest
import ChargeGuardShared

final class ChargeConfigValidationTests: XCTestCase {
    func testDefaultsAreAlreadyValid() {
        XCTAssertEqual(ChargeConfig().validated(), ChargeConfig())
    }

    func testChargeLimitIsClamped() {
        var c = ChargeConfig()
        c.chargeLimit = 5
        XCTAssertEqual(c.validated().chargeLimit, CGConstants.minimumChargeLimit)
        c.chargeLimit = 101
        XCTAssertEqual(c.validated().chargeLimit, CGConstants.maximumChargeLimit)
        c.chargeLimit = 63
        XCTAssertEqual(c.validated().chargeLimit, 63)
    }

    func testSailingRangeIsClamped() {
        var c = ChargeConfig()
        c.sailingRange = 0
        XCTAssertEqual(c.validated().sailingRange, 1)
        c.sailingRange = 50
        XCTAssertEqual(c.validated().sailingRange, 20)
    }

    func testMaximumTemperatureIsClampedAndMadeFinite() {
        var c = ChargeConfig()
        c.maxTemperatureC = 10
        XCTAssertEqual(c.validated().maxTemperatureC, 25)
        c.maxTemperatureC = 80
        XCTAssertEqual(c.validated().maxTemperatureC, 50)
        c.maxTemperatureC = .nan
        XCTAssertEqual(c.validated().maxTemperatureC, 35)
        c.maxTemperatureC = .infinity
        XCTAssertEqual(c.validated().maxTemperatureC, 35)
    }

    func testLowPowerThresholdIsClamped() {
        var c = ChargeConfig()
        c.lowPowerThreshold = 0
        XCTAssertEqual(c.validated().lowPowerThreshold, 5)
        c.lowPowerThreshold = 99
        XCTAssertEqual(c.validated().lowPowerThreshold, 95)
    }

    func testSchedulesAreTruncatedToFiftyAndValidated() {
        var c = ChargeConfig()
        c.schedules = (0..<60).map { ScheduleEntry(hour: 30, minute: -5, action: .setLimit, value: 5, name: "\($0)") }
        let v = c.validated()
        XCTAssertEqual(v.schedules.count, 50)
        XCTAssertEqual(v.schedules.first?.hour, 23)
        XCTAssertEqual(v.schedules.first?.minute, 0)
        XCTAssertEqual(v.schedules.first?.value, CGConstants.minimumChargeLimit)
        XCTAssertEqual(v.schedules.last?.name, "49")
    }

    func testDerivedValues() {
        var c = ChargeConfig()
        XCTAssertTrue(c.hasLimit)
        XCTAssertEqual(c.sailingLowerBound, 75)
        c.chargeLimit = 100
        XCTAssertFalse(c.hasLimit)
        c.chargeLimit = 20
        c.sailingRange = 20
        XCTAssertEqual(c.sailingLowerBound, 15)
    }
}

final class ChargeConfigCodingTests: XCTestCase {
    private func decode(_ json: String) throws -> ChargeConfig {
        try JSONDecoder().decode(ChargeConfig.self, from: Data(json.utf8))
    }

    func testEmptyObjectDecodesToDefaults() throws {
        XCTAssertEqual(try decode("{}"), ChargeConfig())
    }

    func testPartialOlderFileKeepsDefaultsForMissingKeys() throws {
        let c = try decode(#"{"chargeLimit": 70, "sailingMode": true, "obsoleteKey": 1}"#)
        var expected = ChargeConfig()
        expected.chargeLimit = 70
        expected.sailingMode = true
        XCTAssertEqual(c, expected)
    }

    func testUnknownEnumValuesFallBackToDefaults() throws {
        let c = try decode(#"{"sleepBehavior": "hibernateForever", "ledMode": "rainbow", "lowPowerMode": "turbo", "chargeLimit": 60}"#)
        XCTAssertEqual(c.sleepBehavior, .continueAsBefore)
        XCTAssertEqual(c.ledMode, .system)
        XCTAssertEqual(c.lowPowerMode, .unmanaged)
        XCTAssertEqual(c.chargeLimit, 60)
    }

    func testMalformedSchedulesFallBackToEmpty() throws {
        let c = try decode(#"{"schedules": "not a list"}"#)
        XCTAssertEqual(c.schedules, [])
    }

    /// One entry this version can't read (e.g. an action from a newer version) must not
    /// drop every schedule — the empty list would then be saved back over the file.
    func testOneUndecodableScheduleKeepsTheOthers() throws {
        let json = #"""
        {"chargeLimit": 70, "schedules": [
            {"hour": 7, "minute": 30, "action": "topUp", "name": "Before work"},
            {"hour": 9, "action": "teleport", "name": "From the future"},
            null,
            42,
            {"hour": "late", "action": "setLimit"},
            {"hour": 22, "action": "setLimit", "value": 60, "name": "Night"}
        ]}
        """#
        let c = try decode(json)
        XCTAssertEqual(c.chargeLimit, 70)
        XCTAssertEqual(c.schedules.map(\.name), ["Before work", "Night"])
        XCTAssertEqual(c.schedules.map(\.action), [.topUp, .setLimit])
        XCTAssertEqual(ChargeConfig.undecodableScheduleCount(in: Data(json.utf8)), 4)
    }

    func testUndecodableScheduleCountIsZeroForCleanOrMissingLists() throws {
        XCTAssertEqual(ChargeConfig.undecodableScheduleCount(in: Data("{}".utf8)), 0)
        XCTAssertEqual(ChargeConfig.undecodableScheduleCount(in: Data(#"{"schedules": []}"#.utf8)), 0)
        var c = ChargeConfig()
        c.schedules = [ScheduleEntry(), ScheduleEntry(action: .topUp)]
        XCTAssertEqual(ChargeConfig.undecodableScheduleCount(in: try JSONEncoder().encode(c)), 0)
        XCTAssertEqual(ChargeConfig.undecodableScheduleCount(in: Data("not json".utf8)), 0)
    }

    func testContinueAsBeforeExplanationIsHonestAboutSleep() {
        XCTAssertTrue(SleepBehavior.continueAsBefore.explanation.contains("up to 100%"))
    }

    func testRoundTripPreservesEveryField() throws {
        var c = ChargeConfig()
        c.controlEnabled = false
        c.chargeLimit = 65
        c.useHardwarePercentage = true
        c.automaticDischarge = true
        c.sailingMode = true
        c.sailingRange = 7
        c.heatProtection = true
        c.maxTemperatureC = 38.5
        c.sleepBehavior = .preventSleepUntilLimit
        c.preventSleepDuringDischarge = false
        c.preventSleepDuringCalibration = false
        c.preventSleepDuringTopUp = true
        c.ledMode = .chargeAware
        c.ledIndicateChargeLimit = false
        c.ledBlinkDuringDischarge = false
        c.ledOffWhileSleeping = true
        c.lowPowerMode = .onBatteryBelowThreshold
        c.lowPowerThreshold = 30
        c.schedules = [ScheduleEntry(weekdays: [2, 4], hour: 6, minute: 15, action: .topUp, value: 0, name: "Gym")]
        c.historyEnabled = false
        let data = try JSONEncoder().encode(c)
        XCTAssertEqual(try JSONDecoder().decode(ChargeConfig.self, from: data), c)
    }
}

final class ScheduleEntryTests: XCTestCase {
    func testPartialEntryDecodesWithDefaults() throws {
        let id = UUID()
        let json = #"{"id": "\#(id.uuidString)", "hour": 22, "action": "discharge"}"#
        let e = try JSONDecoder().decode(ScheduleEntry.self, from: Data(json.utf8))
        XCTAssertEqual(e.id, id)
        XCTAssertTrue(e.enabled)
        XCTAssertEqual(e.weekdays, [])
        XCTAssertEqual(e.hour, 22)
        XCTAssertEqual(e.minute, 0)
        XCTAssertEqual(e.action, .discharge)
        XCTAssertEqual(e.value, 80)
        XCTAssertEqual(e.name, "")
        XCTAssertTrue(e.runIfMissed, "entries saved before the option existed catch up missed runs")
    }

    func testRunIfMissedRoundTrips() throws {
        let e = ScheduleEntry(hour: 7, minute: 30, action: .topUp, runIfMissed: false)
        let decoded = try JSONDecoder().decode(ScheduleEntry.self, from: JSONEncoder().encode(e))
        XCTAssertFalse(decoded.runIfMissed)
        XCTAssertEqual(decoded, e)
    }

    func testEmptyEntryGetsAFreshID() throws {
        let a = try JSONDecoder().decode(ScheduleEntry.self, from: Data("{}".utf8))
        let b = try JSONDecoder().decode(ScheduleEntry.self, from: Data("{}".utf8))
        XCTAssertNotEqual(a.id, b.id)
        XCTAssertEqual(a.action, .setLimit)
        XCTAssertEqual(a.hour, 8)
    }

    func testRoundTrip() throws {
        let e = ScheduleEntry(enabled: false, weekdays: [1, 7], hour: 21, minute: 45, action: .pauseCharging,
                              value: 90, name: "Evening")
        XCTAssertEqual(try JSONDecoder().decode(ScheduleEntry.self, from: JSONEncoder().encode(e)), e)
    }

    func testValidatedClampsEveryField() {
        let e = ScheduleEntry(weekdays: [0, 1, 7, 8], hour: -1, minute: 75, action: .pauseCharging, value: 5000,
                              name: String(repeating: "x", count: 120)).validated()
        XCTAssertEqual(e.weekdays, [1, 7])
        XCTAssertEqual(e.hour, 0)
        XCTAssertEqual(e.minute, 59)
        XCTAssertEqual(e.value, 24 * 60)
        XCTAssertEqual(e.name.count, 80)

        XCTAssertEqual(ScheduleEntry(action: .pauseCharging, value: 0).validated().value, 1)
        XCTAssertEqual(ScheduleEntry(action: .setLimit, value: 150).validated().value, 100)
        XCTAssertEqual(ScheduleEntry(action: .topUp, value: 150).validated().value, 150, "value unused for top up")
    }

    func testOnlyLimitAndPauseUseTheValue() {
        let usesValue = ScheduleActionKind.allCases.filter(\.usesValue)
        XCTAssertEqual(Set(usesValue), [.setLimit, .pauseCharging])
    }
}
