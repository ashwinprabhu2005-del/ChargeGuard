import Foundation
import ChargeGuardShared

/// Daily battery-health log in `health.csv`:
/// `date,cycleCount,maxCapacitymAh,designCapacitymAh,healthPercent`, one line per local day.
final class HealthLog {
    static let header = "date,cycleCount,maxCapacitymAh,designCapacitymAh,healthPercent"

    let path: String
    private(set) var lastLoggedDay: String?

    init(path: String) {
        self.path = path
        lastLoggedDay = HealthLog.lastDay(inFileAt: path)
    }

    /// Appends today's line unless one was already written today. Returns true when a line
    /// was written. Snapshots without a battery or without a design capacity are skipped.
    @discardableResult
    func recordIfNeeded(_ snapshot: BatterySnapshot, now: Date, calendar: Calendar) throws -> Bool {
        guard snapshot.hasBattery, snapshot.designCapacitymAh > 0 else { return false }
        let day = HealthLog.dayKey(now, calendar: calendar)
        guard day != lastLoggedDay else { return false }
        let line = HealthLog.line(day: day, snapshot: snapshot)
        try AtomicFile.append(Data((line + "\n").utf8), to: path,
                              headerIfEmpty: Data((HealthLog.header + "\n").utf8))
        lastLoggedDay = day
        return true
    }

    static func line(day: String, snapshot: BatterySnapshot) -> String {
        "\(day),\(snapshot.cycleCount),\(snapshot.maxCapacitymAh),\(snapshot.designCapacitymAh)," +
            String(format: "%.1f", snapshot.healthPercent)
    }

    /// `yyyy-MM-dd` in the calendar's time zone.
    static func dayKey(_ date: Date, calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    private static func lastDay(inFileAt path: String) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        let last = text.split(separator: "\n").last { !$0.isEmpty && !$0.hasPrefix("date,") }
        return last.flatMap { $0.split(separator: ",", maxSplits: 1).first.map(String.init) }
    }
}
