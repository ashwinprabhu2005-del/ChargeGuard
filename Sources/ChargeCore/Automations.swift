import Foundation
import ChargeGuardShared

/// Scheduled actions: which entries are due right now.
enum ScheduleEvaluator {
    /// An entry fires at most once within this window. The helper checks at least every 30 s,
    /// so a matching minute is seen two or three times; this keeps it to one firing.
    static let dedupeWindow: TimeInterval = 90

    static func dueSchedules(config: ChargeConfig, state: inout ControllerState, now: Date,
                             calendar: Calendar) -> [ScheduleEntry] {
        // Forget fire times of entries that no longer exist.
        let liveIDs = Set(config.schedules.map { $0.id.uuidString })
        state.lastScheduleFire = state.lastScheduleFire.filter { liveIDs.contains($0.key) }

        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: now)
        guard let weekday = parts.weekday, let hour = parts.hour, let minute = parts.minute else { return [] }

        var due: [ScheduleEntry] = []
        for entry in config.schedules where entry.enabled {
            guard entry.hour == hour, entry.minute == minute else { continue }
            guard entry.weekdays.isEmpty || entry.weekdays.contains(weekday) else { continue }
            let key = entry.id.uuidString
            // `abs`: a fire time in the future (clock moved backwards) only blocks within the
            // window, never for the whole time the clock is behind.
            if let lastFire = state.lastScheduleFire[key], abs(now.timeIntervalSince(lastFire)) < dedupeWindow {
                continue
            }
            state.lastScheduleFire[key] = now
            due.append(entry)
        }
        return due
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
