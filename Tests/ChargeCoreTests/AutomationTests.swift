import XCTest
@testable import ChargeCore
import ChargeGuardShared

final class ScheduleTests: XCTestCase {
    private var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private func date(_ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour, minute: minute, second: second))!
    }

    private func config(_ entries: ScheduleEntry...) -> ChargeConfig {
        var c = ChargeConfig()
        c.schedules = entries
        return c
    }

    private func due(_ config: ChargeConfig, _ state: inout ControllerState, at now: Date) -> [ScheduleEntry] {
        ChargeController.dueSchedules(config: config, state: &state, now: now, calendar: calendar)
    }

    func testReferenceCalendar() {
        XCTAssertEqual(calendar.component(.weekday, from: date(11, 12, 0)), 2, "2027-01-11 is a Monday")
    }

    func testDueAtTheMatchingMinuteAndMarkedAsFired() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        let now = date(11, 7, 30, 12)
        XCTAssertEqual(due(config(entry), &state, at: now), [entry])
        XCTAssertEqual(state.lastScheduleFire[entry.id.uuidString], now)
    }

    func testNotDueAtOtherTimes() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 29, 59)), [])
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 31)), [])
        XCTAssertEqual(due(config(entry), &state, at: date(11, 8, 30)), [])
        XCTAssertTrue(state.lastScheduleFire.isEmpty)
    }

    func testWeekdayFilter() {
        let mondays = ScheduleEntry(weekdays: [2], hour: 22, minute: 0, action: .setLimit, value: 60)
        var state = ControllerState()
        XCTAssertEqual(due(config(mondays), &state, at: date(11, 22, 0)), [mondays])  // Monday
        XCTAssertEqual(due(config(mondays), &state, at: date(12, 22, 0)), [])         // Tuesday
        XCTAssertEqual(due(config(mondays), &state, at: date(18, 22, 0)), [mondays])  // next Monday
    }

    func testWorkdaysAndWeekendSelections() {
        let workdays = ScheduleEntry(weekdays: [2, 3, 4, 5, 6], hour: 7, minute: 0, action: .topUp)
        let weekend = ScheduleEntry(weekdays: [1, 7], hour: 7, minute: 0, action: .setLimit, value: 60)
        var state = ControllerState()
        var fired: [Int: [ScheduleEntry]] = [:]
        for day in 10...16 { // Sunday 10th … Saturday 16th
            fired[day] = due(config(workdays, weekend), &state, at: date(day, 7, 0))
        }
        XCTAssertEqual(fired[10], [weekend])
        XCTAssertEqual(fired[16], [weekend])
        for day in 11...15 { XCTAssertEqual(fired[day], [workdays], "day \(day)") }
    }

    func testEmptyWeekdaysMeansEveryDay() {
        let daily = ScheduleEntry(weekdays: [], hour: 6, minute: 45, action: .pauseCharging, value: 30)
        var state = ControllerState()
        for day in 10...16 {
            XCTAssertEqual(due(config(daily), &state, at: date(day, 6, 45)), [daily], "day \(day)")
        }
    }

    func testFiresOnceWithin90Seconds() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 30, 0)), [entry])
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 30, 30)), [])
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 30, 59)), [])
        XCTAssertEqual(state.lastScheduleFire[entry.id.uuidString], date(11, 7, 30, 0))
    }

    func testFiresAgainTheNextDay() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 30)), [entry])
        XCTAssertEqual(due(config(entry), &state, at: date(12, 7, 30)), [entry])
    }

    func testPrunesFireTimesOfDeletedEntries() {
        let kept = ScheduleEntry(hour: 9, minute: 0, action: .resumeCharging)
        var state = ControllerState()
        state.lastScheduleFire = ["deleted-entry": date(10, 9, 0), kept.id.uuidString: date(10, 9, 0)]
        _ = due(config(kept), &state, at: date(11, 12, 0))
        XCTAssertEqual(Set(state.lastScheduleFire.keys), [kept.id.uuidString])

        _ = due(config(), &state, at: date(11, 12, 0))
        XCTAssertTrue(state.lastScheduleFire.isEmpty)
    }

    func testDisabledEntriesNeverFire() {
        let disabled = ScheduleEntry(enabled: false, hour: 7, minute: 30, action: .discharge)
        var state = ControllerState()
        XCTAssertEqual(due(config(disabled), &state, at: date(11, 7, 30)), [])
        XCTAssertNil(state.lastScheduleFire[disabled.id.uuidString])
    }

    func testSeveralEntriesInTheSameMinuteAllFireInOrder() {
        let first = ScheduleEntry(hour: 20, minute: 0, action: .setLimit, value: 60, name: "first")
        let second = ScheduleEntry(hour: 20, minute: 0, action: .discharge, name: "second")
        let other = ScheduleEntry(hour: 21, minute: 0, action: .topUp)
        var state = ControllerState()
        XCTAssertEqual(due(config(first, other, second), &state, at: date(11, 20, 0)), [first, second])
    }

    func testClockMovedBackwardsDoesNotBlockForLong() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        state.lastScheduleFire[entry.id.uuidString] = date(12, 7, 30) // "tomorrow"
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 30)), [entry])
    }

    func testUsesTheCalendarsTimeZone() {
        var newYork = Calendar(identifier: .gregorian)
        newYork.timeZone = TimeZone(identifier: "America/New_York")!
        let entry = ScheduleEntry(hour: 3, minute: 0, action: .topUp)
        var state = ControllerState()
        let utcEight = date(11, 8, 0) // 03:00 in New York (EST, UTC-5)
        XCTAssertEqual(ChargeController.dueSchedules(config: config(entry), state: &state, now: utcEight,
                                                     calendar: newYork), [entry])
        XCTAssertEqual(due(config(entry), &state, at: date(12, 8, 0)), [], "03:00 entry is not due at 08:00 UTC")
    }
}

final class LowPowerModeTargetTests: XCTestCase {
    private func target(_ policy: LowPowerModePolicy, plugged: Bool, percent: Int, hardware: Int? = nil,
                        threshold: Int = 20, useHardware: Bool = false) -> Bool? {
        var config = ChargeConfig()
        config.lowPowerMode = policy
        config.lowPowerThreshold = threshold
        config.useHardwarePercentage = useHardware
        let reading = BatteryReading(percent: percent, hardwarePercent: hardware ?? percent, pluggedIn: plugged,
                                     isCharging: false, fullyCharged: false, temperatureC: 30, timestamp: referenceDate)
        return ChargeController.lowPowerModeTarget(config: config, reading: reading)
    }

    func testUnmanagedLeavesItAlone() {
        XCTAssertNil(target(.unmanaged, plugged: false, percent: 5))
        XCTAssertNil(target(.unmanaged, plugged: true, percent: 90))
    }

    func testAlwaysOffAndAlwaysOn() {
        XCTAssertEqual(target(.alwaysOff, plugged: false, percent: 5), false)
        XCTAssertEqual(target(.alwaysOn, plugged: true, percent: 90), true)
    }

    func testOnBatteryOnly() {
        XCTAssertEqual(target(.onBatteryOnly, plugged: false, percent: 90), true)
        XCTAssertEqual(target(.onBatteryOnly, plugged: true, percent: 10), false)
    }

    func testOnBatteryBelowThreshold() {
        XCTAssertEqual(target(.onBatteryBelowThreshold, plugged: false, percent: 20), true)
        XCTAssertEqual(target(.onBatteryBelowThreshold, plugged: false, percent: 21), false)
        XCTAssertEqual(target(.onBatteryBelowThreshold, plugged: true, percent: 5), false)
    }

    func testThresholdUsesTheConfiguredPercentage() {
        XCTAssertEqual(target(.onBatteryBelowThreshold, plugged: false, percent: 22, hardware: 19, useHardware: true), true)
        XCTAssertEqual(target(.onBatteryBelowThreshold, plugged: false, percent: 22, hardware: 19, useHardware: false), false)
    }

    func testThresholdIsClamped() {
        // A threshold of 1% is clamped to 5%.
        XCTAssertEqual(target(.onBatteryBelowThreshold, plugged: false, percent: 5, threshold: 1), true)
        XCTAssertEqual(target(.onBatteryBelowThreshold, plugged: false, percent: 6, threshold: 1), false)
    }
}
