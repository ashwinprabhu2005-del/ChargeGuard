import Foundation
import SwiftUI
import ChargeGuardShared

/// Presentation helpers for `ScheduleEntry`: weekday ordering/symbols, times, action text.
///
/// Weekdays use Foundation's calendar numbering (1 = Sunday … 7 = Saturday), which is also
/// what the helper's `dueSchedules` compares against. The chips are ordered by the user's
/// locale (`Calendar.firstWeekday`), so a US locale shows S M T W T F S and most European
/// locales start on Monday.
enum ScheduleFormat {
    static let weekdays: Set<Int> = [2, 3, 4, 5, 6]
    static let weekend: Set<Int> = [1, 7]
    static let allDays: Set<Int> = Set(1...7)

    /// Weekday numbers in display order for the current locale.
    static var orderedWeekdays: [Int] {
        let first = Calendar.current.firstWeekday   // 1...7
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }

    /// One-letter symbol ("S", "M", …) for a calendar weekday.
    static func shortSymbol(_ weekday: Int) -> String {
        let symbols = Calendar.current.veryShortStandaloneWeekdaySymbols
        guard (1...7).contains(weekday), symbols.count == 7 else { return "?" }
        return symbols[weekday - 1]
    }

    /// Full localized name ("Monday") for a calendar weekday.
    static func fullName(_ weekday: Int) -> String {
        let symbols = Calendar.current.standaloneWeekdaySymbols
        guard (1...7).contains(weekday), symbols.count == 7 else { return "?" }
        return symbols[weekday - 1]
    }

    /// True when the entry runs on every day (empty set or all seven days).
    static func isEveryDay(_ days: Set<Int>) -> Bool {
        days.isEmpty || days == allDays
    }

    /// "Every day", "Every weekday", "Every weekend", "Every Monday and Friday".
    static func daysPhrase(_ days: Set<Int>) -> String {
        if isEveryDay(days) { return "Every day" }
        if days == weekdays { return "Every weekday" }
        if days == weekend { return "Every weekend" }
        let names = orderedWeekdays.filter(days.contains).map(fullName)
        return "Every " + (ListFormatter.localizedString(byJoining: names))
    }

    /// Locale-aware time of day ("7:30 AM" / "07:30").
    static func time(hour: Int, minute: Int) -> String {
        date(hour: hour, minute: minute).formatted(date: .omitted, time: .shortened)
    }

    /// Today's date at the given time (used to drive a `DatePicker`).
    static func date(hour: Int, minute: Int) -> Date {
        Calendar.current.date(bySettingHour: min(max(hour, 0), 23), minute: min(max(minute, 0), 59),
                              second: 0, of: Date()) ?? Date()
    }

    /// Human sentence for what the entry does, e.g. "Set limit to 60%".
    static func actionDescription(_ entry: ScheduleEntry) -> String {
        actionDescription(entry.action, value: entry.value)
    }

    static func actionDescription(_ action: ScheduleActionKind, value: Int) -> String {
        switch action {
        case .setLimit: return "Set limit to \(value)%"
        case .topUp: return "Top up to 100%"
        case .discharge: return "Discharge to the limit"
        case .startCalibration: return "Start calibration"
        case .enableControl: return "Turn charge control on"
        case .disableControl: return "Turn charge control off"
        case .pauseCharging: return "Pause charging for \(PBFormat.duration(minutes: value))"
        case .resumeCharging: return "Resume charging"
        }
    }

    static func symbol(for action: ScheduleActionKind) -> String {
        switch action {
        case .setLimit: return "gauge.with.dots.needle.67percent"
        case .topUp: return "bolt.fill"
        case .discharge: return "battery.25percent"
        case .startCalibration: return "slider.horizontal.3"
        case .enableControl: return "power"
        case .disableControl: return "power.dotted"
        case .pauseCharging: return "pause.fill"
        case .resumeCharging: return "play.fill"
        }
    }

    static func tint(for action: ScheduleActionKind) -> Color {
        switch action {
        case .setLimit: return .accentColor
        case .topUp, .enableControl, .resumeCharging: return CGTheme.charging
        case .discharge: return CGTheme.discharging
        case .startCalibration: return .purple
        case .disableControl: return .indigo
        case .pauseCharging: return CGTheme.paused
        }
    }

    /// Default `value` when switching an entry to `action`.
    static func defaultValue(for action: ScheduleActionKind) -> Int {
        switch action {
        case .setLimit: return 80
        case .pauseCharging: return 60
        default: return 0
        }
    }

    /// Stepper range and step for value-carrying actions.
    static func valueRange(for action: ScheduleActionKind) -> (range: ClosedRange<Int>, step: Int) {
        switch action {
        case .pauseCharging: return (15...(24 * 60), 15)
        default: return (CGConstants.minimumChargeLimit...CGConstants.maximumChargeLimit, 5)
        }
    }

    static func valueText(for action: ScheduleActionKind, value: Int) -> String {
        action == .pauseCharging ? PBFormat.duration(minutes: value) : "\(value)%"
    }
}

// MARK: - Weekday chips

/// Read-only S M T W T F S chips (active days highlighted), or an "Every day" capsule.
struct ScheduleWeekdayChips: View {
    let weekdays: Set<Int>
    var tint: Color = .accentColor

    var body: some View {
        if ScheduleFormat.isEveryDay(weekdays) {
            Text("Every day")
                .font(.caption.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Capsule().fill(tint.opacity(0.16)))
                .accessibilityLabel("Runs every day")
        } else {
            HStack(spacing: 4) {
                ForEach(ScheduleFormat.orderedWeekdays, id: \.self) { day in
                    let active = weekdays.contains(day)
                    Text(ScheduleFormat.shortSymbol(day))
                        .font(.caption.weight(.semibold))
                        .frame(width: 22, height: 22)
                        .foregroundStyle(active ? Color.white : Color.secondary)
                        .background(Circle().fill(active ? tint : Color.primary.opacity(0.07)))
                        .help(ScheduleFormat.fullName(day))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Runs " + ScheduleFormat.daysPhrase(weekdays).lowercased())
        }
    }
}

/// Toggleable weekday circles for the editor. An empty selection means "every day", so all
/// circles show as selected; switching one off starts from all seven days.
struct ScheduleWeekdayPicker: View {
    @Binding var selection: Set<Int>

    static func toggled(_ day: Int, in selection: Set<Int>) -> Set<Int> {
        var days = selection.isEmpty ? Set(1...7) : selection
        if days.contains(day) { days.remove(day) } else { days.insert(day) }
        // All seven is stored as "every day" (empty), like `normalized()` does on save.
        return days.count == 7 ? [] : days
    }

    var body: some View {
        HStack(spacing: 6) {
            ForEach(ScheduleFormat.orderedWeekdays, id: \.self) { day in
                let active = selection.isEmpty || selection.contains(day)
                Button {
                    selection = Self.toggled(day, in: selection)
                } label: {
                    Text(ScheduleFormat.shortSymbol(day))
                        .font(.callout.weight(.semibold))
                        .frame(width: 30, height: 30)
                        .foregroundStyle(active ? Color.white : Color.primary)
                        .background(Circle().fill(active ? Color.accentColor : Color.primary.opacity(0.08)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(ScheduleFormat.fullName(day))
                .accessibilityLabel(ScheduleFormat.fullName(day))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}
