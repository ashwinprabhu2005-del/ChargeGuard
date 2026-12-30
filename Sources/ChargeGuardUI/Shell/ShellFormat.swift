import Foundation
import ChargeGuardShared

/// Compact number formatting shared by the menu bar icon, popover and status menu.
enum ShellFormat {
    /// "+25.5 W" / "−5.0 W" / "0 W".
    static func signedWatts(_ w: Double, decimals: Int = 1) -> String {
        guard w.isFinite, abs(w) >= 0.05 else { return "0 W" }
        let sign = w > 0 ? "+" : "−"
        return sign + String(format: "%.\(decimals)f W", abs(w))
    }

    /// Short menu-bar form: "+25W" / "−5W".
    static func compactWatts(_ w: Double) -> String {
        guard w.isFinite, abs(w) >= 0.5 else { return "0W" }
        return (w > 0 ? "+" : "−") + String(format: "%.0fW", abs(w))
    }

    static func watts(_ w: Double) -> String {
        guard w.isFinite else { return "—" }
        return w >= 10 ? String(format: "%.0f W", w) : String(format: "%.1f W", w)
    }

    /// "0.44 W / 65 W": drawn now, out of what the adapter can supply.
    static func adapterPower(_ w: Double?, rated: Int?) -> String {
        let now = w.flatMap { $0.isFinite ? String(format: "%.2f W", $0) : nil } ?? "—"
        return rated.map { "\(now) / \($0) W" } ?? now
    }

    /// "21 mA" below one amp, "2.05 A" above.
    static func current(_ a: Double?) -> String {
        guard let a, a.isFinite else { return "—" }
        let milliamps = (a * 1000).rounded()
        return abs(milliamps) < 1000 ? String(format: "%.0f mA", milliamps) : String(format: "%.2f A", a)
    }

    static func voltage(_ v: Double?) -> String {
        guard let v, v.isFinite else { return "—" }
        return String(format: "%.2f V", v)
    }

    static func temperature(_ c: Double, decimals: Int = 1) -> String {
        guard c.isFinite, c > -50 else { return "—" }
        return String(format: "%.\(decimals)f °C", c)
    }

    /// "4:12" (hours:minutes) for the menu bar.
    static func clock(minutes: Int) -> String {
        String(format: "%d:%02d", minutes / 60, minutes % 60)
    }

    /// "42 min" / "3 h 05 min".
    static func duration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }

    /// The same for the popover's narrow figures ("3h 55m"): the long form is cut off there.
    static func compactDuration(minutes: Int) -> String {
        if minutes < 60 { return "\(minutes) min" }
        return String(format: "%dh %02dm", minutes / 60, minutes % 60)
    }

    /// Relevant remaining time (see `AppModel.timeEstimate`): to the limit while charging
    /// toward it, to full during Top Up, to the target while discharging, to empty on battery.
    @MainActor
    static func remainingMinutes(_ model: AppModel) -> Int? {
        model.timeEstimate?.minutes
    }

    @MainActor
    static func timeCaption(_ model: AppModel) -> String {
        if let estimate = model.timeEstimate { return estimate.caption }
        return model.battery.externalConnected ? "Time" : "Remaining"
    }

    static func time(_ date: Date) -> String {
        date.formatted(date: .omitted, time: .shortened)
    }
}
