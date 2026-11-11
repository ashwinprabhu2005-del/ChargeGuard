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
        XCTAssertEqual(state.lastScheduleFire[key(entry)], now)
    }

    private func key(_ entry: ScheduleEntry) -> String { ScheduleEvaluator.fireKey(for: entry) }

    func testNotDueBeforeItsTime() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 29, 59)), [])
        XCTAssertEqual(state.lastScheduleFire[key(entry)], date(11, 7, 29, 59), "first sighting is remembered")
    }

    func testANewEntryDoesNotRunForATimeThatAlreadyPassed() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 31)), [], "created a minute too late")
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 45)), [])
        XCTAssertEqual(due(config(entry), &state, at: date(12, 7, 30)), [entry], "runs the next day")

        var fresh = ControllerState()
        XCTAssertEqual(due(config(entry), &fresh, at: date(11, 8, 30)), [])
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
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 45)), [], "a run that happened is not caught up")
        XCTAssertEqual(state.lastScheduleFire[key(entry)], date(11, 7, 30, 0))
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
        state.lastScheduleFire = ["deleted-entry": date(10, 9, 0), key(kept): date(10, 9, 0)]
        _ = due(config(kept), &state, at: date(11, 12, 0))
        XCTAssertEqual(Set(state.lastScheduleFire.keys), [key(kept)])

        _ = due(config(), &state, at: date(11, 12, 0))
        XCTAssertTrue(state.lastScheduleFire.isEmpty)
    }

    func testDisabledEntriesNeverFire() {
        let disabled = ScheduleEntry(enabled: false, hour: 7, minute: 30, action: .discharge)
        var state = ControllerState()
        XCTAssertEqual(due(config(disabled), &state, at: date(11, 7, 30)), [])
        XCTAssertNil(state.lastScheduleFire[key(disabled)])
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
        state.lastScheduleFire[key(entry)] = date(12, 7, 30) // "tomorrow"
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 30)), [entry])
    }

    func testClockMovedBackwardsOutsideTheMinuteRearmsWithoutRunning() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        state.lastScheduleFire[key(entry)] = date(12, 7, 30) // "tomorrow"
        XCTAssertEqual(due(config(entry), &state, at: date(11, 8, 0)), [])
        XCTAssertEqual(state.lastScheduleFire[key(entry)], date(11, 8, 0))
        XCTAssertEqual(due(config(entry), &state, at: date(12, 7, 30)), [entry])
    }

    // MARK: Missed runs (Mac asleep at the scheduled time)

    func testMissedWhileAsleepRunsAtWake() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp, name: "Before work")
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(10, 23, 0)), [], "last check before the lid closed")
        XCTAssertEqual(due(config(entry), &state, at: date(11, 8, 10)), [entry], "woke 40 minutes late")
        XCTAssertEqual(state.lastScheduleFire[key(entry)], date(11, 8, 10))
        XCTAssertEqual(due(config(entry), &state, at: date(11, 8, 10, 30)), [], "only once")
        XCTAssertEqual(due(config(entry), &state, at: date(12, 7, 30)), [entry], "back on time the next day")
    }

    func testMissedRunIsDroppedAfterTheCatchUpWindow() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        _ = due(config(entry), &state, at: date(10, 23, 0))
        XCTAssertEqual(due(config(entry), &state, at: date(11, 9, 29)), [entry], "just under two hours late")

        var late = ControllerState()
        _ = due(config(entry), &late, at: date(10, 23, 0))
        XCTAssertEqual(due(config(entry), &late, at: date(11, 9, 31)), [], "more than two hours late")
        XCTAssertEqual(due(config(entry), &late, at: date(12, 7, 30)), [entry])
    }

    func testRunIfMissedOffSkipsMissedRuns() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp, runIfMissed: false)
        var state = ControllerState()
        _ = due(config(entry), &state, at: date(10, 23, 0))
        XCTAssertEqual(due(config(entry), &state, at: date(11, 7, 45)), [])
        XCTAssertEqual(due(config(entry), &state, at: date(12, 7, 30, 20)), [entry], "on time still runs")
    }

    func testMissedRunRespectsWeekdays() {
        let mondays = ScheduleEntry(weekdays: [2], hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        _ = due(config(mondays), &state, at: date(11, 6, 0))                        // Monday
        XCTAssertEqual(due(config(mondays), &state, at: date(11, 8, 0)), [mondays])  // Monday, missed
        _ = due(config(mondays), &state, at: date(12, 6, 0))                        // Tuesday
        XCTAssertEqual(due(config(mondays), &state, at: date(12, 8, 0)), [])         // not a Monday
    }

    func testEditingTheTimeDoesNotRunItForAnEarlierTimeToday() {
        var entry = ScheduleEntry(hour: 9, minute: 0, action: .discharge)
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(10, 9, 0)), [entry])
        entry.hour = 7  // edited at 8:00 on the next day
        XCTAssertEqual(due(config(entry), &state, at: date(11, 8, 0)), [])
        XCTAssertEqual(due(config(entry), &state, at: date(12, 7, 0)), [entry])
    }

    func testReenablingDoesNotCatchUpRunsMissedWhileDisabled() {
        var entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        XCTAssertEqual(due(config(entry), &state, at: date(10, 7, 30)), [entry])
        entry.enabled = false
        _ = due(config(entry), &state, at: date(11, 7, 0))
        entry.enabled = true
        XCTAssertEqual(due(config(entry), &state, at: date(11, 8, 0)), [], "the 7:30 run passed while disabled")
        XCTAssertEqual(due(config(entry), &state, at: date(12, 7, 30)), [entry])
    }

    func testSeveralMissedRunsHappenInScheduledOrder() {
        let evening = ScheduleEntry(hour: 7, minute: 0, action: .setLimit, value: 80, name: "later")
        let morning = ScheduleEntry(hour: 6, minute: 0, action: .setLimit, value: 100, name: "earlier")
        var state = ControllerState()
        _ = due(config(evening, morning), &state, at: date(11, 5, 0))
        XCTAssertEqual(due(config(evening, morning), &state, at: date(11, 7, 30)), [morning, evening],
                       "the limit set last is the one scheduled last")
    }

    func testOldStyleFireKeysAreForgottenWithoutRunning() {
        let entry = ScheduleEntry(hour: 7, minute: 30, action: .topUp)
        var state = ControllerState()
        state.lastScheduleFire = [entry.id.uuidString: date(9, 7, 30)]  // written by an older version
        XCTAssertEqual(due(config(entry), &state, at: date(11, 8, 0)), [])
        XCTAssertEqual(Set(state.lastScheduleFire.keys), [key(entry)])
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

    // MARK: Daylight saving time (America/New_York, 2026)

    private var newYork: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        return c
    }

    /// Checks every minute from `start` for `minutes` minutes; returns the instants it ran.
    private func runs(_ entry: ScheduleEntry, from start: Date, minutes: Int, calendar: Calendar) -> [Date] {
        var state = ControllerState()
        var fired: [Date] = []
        for minute in 0..<minutes {
            let now = start.addingTimeInterval(TimeInterval(minute * 60 + 5))
            if !ChargeController.dueSchedules(config: config(entry), state: &state, now: now, calendar: calendar).isEmpty {
                fired.append(now)
            }
        }
        return fired
    }

    func testRepeatedHourOnFallBackDayRunsOnce() {
        // 2026-11-01: 01:00–01:59 happens twice (EDT, then EST).
        let entry = ScheduleEntry(hour: 1, minute: 30, action: .topUp)
        let start = newYork.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 23, minute: 0))!
        XCTAssertEqual(runs(entry, from: start, minutes: 5 * 60, calendar: newYork).count, 1)
    }

    func testSkippedHourOnSpringForwardDayStillRuns() {
        // 2026-03-08: 02:00–02:59 does not exist; a 02:30 entry runs once, right after the gap.
        let entry = ScheduleEntry(hour: 2, minute: 30, action: .topUp)
        let start = newYork.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 0, minute: 0))!
        let fired = runs(entry, from: start, minutes: 5 * 60, calendar: newYork)
        XCTAssertEqual(fired.count, 1)
        XCTAssertEqual(fired.first.map { newYork.component(.hour, from: $0) }, 3)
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
