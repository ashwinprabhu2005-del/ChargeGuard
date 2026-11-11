import Foundation
import ChargeGuardShared

/// Scheduled actions: which entries are due right now.
///
/// An entry runs at its scheduled minute. If nothing was checking at that minute (the Mac was
/// asleep, the helper not running), an entry with `runIfMissed` still runs at the next check
/// within `ScheduleEntry.catchUpWindow` — a 7:30 Top Up on a laptop that sleeps until 8:10
/// runs at 8:10.
///
/// `state.lastScheduleFire` remembers, per entry, when it last ran — or, for an entry seen
/// for the first time, when it was first seen. Only occurrences after that time are caught
/// up, so creating an entry, editing its time or days, or re-enabling it never runs it for
/// a time that already passed. Keys include the time and days (`fireKey`), so an edit counts
/// as a new entry, and disabled entries are forgotten.
enum ScheduleEvaluator {
    /// A run counts as on time within its scheduled minute.
    static let onTimeWindow: TimeInterval = 60

    static func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date,
                             calendar: Calendar) -> [ScheduleEntry] {
        let enabled = config.schedules.filter(\.enabled)
        // Forget entries that were deleted, disabled or edited (their key changed).
        let liveKeys = Set(enabled.map(fireKey(for:)))
        state.lastScheduleFire = state.lastScheduleFire.filter { liveKeys.contains($0.key) }

        var due: [(occurrence: Date, index: Int, entry: ScheduleEntry)] = []
        for (index, entry) in enabled.enumerated() {
            let key = fireKey(for: entry)
            let occurrence = mostRecentOccurrence(of: entry, atOrBefore: now, calendar: calendar)
            let lateness = occurrence.map { now.timeIntervalSince($0) } ?? .infinity

            if let last = state.lastScheduleFire[key], last <= now {
                // Known entry: run each occurrence after the last run (or first sighting) once.
                guard let occurrence, last < occurrence else { continue }
                let allowedDelay = entry.runIfMissed ? ScheduleEntry.catchUpWindow : onTimeWindow
                guard lateness < allowedDelay else { continue }
            } else {
                // First sighting (new, edited or re-enabled entry), or a "last run" in the
                // future because the clock moved backwards: only an on-time run counts;
                // otherwise remember now so that later missed occurrences can be caught up.
                guard lateness < onTimeWindow else {
                    state.lastScheduleFire[key] = now
                    continue
                }
            }
            state.lastScheduleFire[key] = now
            due.append((occurrence ?? now, index, entry))
        }
        // Catch-up runs happen in the order they were scheduled (a later "set limit" wins);
        // entries for the same minute keep their list order.
        return due.sorted { ($0.occurrence, $0.index) < ($1.occurrence, $1.index) }.map(\.entry)
    }

    /// `lastScheduleFire` key: the entry id plus everything that decides when it runs.
    static func fireKey(for entry: ScheduleEntry) -> String {
        let days = entry.weekdays.sorted().map(String.init).joined(separator: ",")
        return "\(entry.id.uuidString)@\(entry.hour):\(entry.minute)/\(days.isEmpty ? "daily" : days)"
    }

    /// The latest scheduled time at or before `now`, looking back one day (enough for the
    /// catch-up window). nil when the entry was not scheduled in that time, or its time is
    /// invalid.
    static func mostRecentOccurrence(of entry: ScheduleEntry, atOrBefore now: Date, calendar: Calendar) -> Date? {
        guard (0...23).contains(entry.hour), (0...59).contains(entry.minute) else { return nil }
        for daysBack in 0...1 {
            guard let day = calendar.date(byAdding: .day, value: -daysBack, to: now),
                  let candidate = calendar.date(bySettingHour: entry.hour, minute: entry.minute, second: 0, of: day),
                  candidate <= now else { continue }
            let weekday = calendar.component(.weekday, from: candidate)
            if entry.weekdays.isEmpty || entry.weekdays.contains(weekday) { return candidate }
        }
        return nil
    }
}

/// Low Power Mode policy.
enum LowPowerModePolicyEvaluator {
    static func target(config rawConfig: ChargeConfig, reading: BatteryReading) -> Bool? {
        let config = rawConfig.validated()
        switch config.lowPowerMode {
        case .unmanaged:
            return nil
        case .alwaysOff:
            return false
        case .alwaysOn:
            return true
        case .onBatteryOnly:
            return !reading.pluggedIn
        case .onBatteryBelowThreshold:
            let percent = reading.effectivePercent(useHardware: config.useHardwarePercentage)
            return !reading.pluggedIn && percent <= config.lowPowerThreshold
        }
    }
}
