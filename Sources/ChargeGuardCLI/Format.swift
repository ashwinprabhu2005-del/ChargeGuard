import Foundation
import ChargeGuardShared

/// Human-readable formatting of values shown by the CLI.
enum Format {
    static func number(_ value: Double, decimals: Int = 1) -> String {
        if value == value.rounded() { return String(Int(value)) }
        return String(format: "%.\(decimals)f", value)
    }

    static func percent(_ value: Double) -> String { String(format: "%.1f%%", value) }

    static func temperature(_ celsius: Double) -> String { String(format: "%.1f °C", celsius) }

    static func watts(_ value: Double, signed: Bool = false) -> String {
        String(format: signed ? "%+.1f W" : "%.1f W", value)
    }

    static func volts(_ value: Double) -> String { String(format: "%.2f V", value) }

    static func amps(_ value: Double) -> String { String(format: "%+.2f A", value) }

    static func onOff(_ value: Bool) -> String { value ? "On" : "Off" }

    static func yesNo(_ value: Bool) -> String { value ? "Yes" : "No" }

    /// "42 min", "2 h 05 min".
    static func duration(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(minutes) min" }
        return String(format: "%d h %02d min", minutes / 60, minutes % 60)
    }

    /// "1 h 20 min" / "45 s" for elapsed seconds.
    static func duration(seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds)) s" }
        return duration(minutes: Int(seconds / 60))
    }

    /// Short time for today ("14:30"), date and time otherwise ("Nov 12, 14:30").
    static func time(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return date.formatted(date: .omitted, time: .shortened)
        }
        return dateTime(date)
    }

    /// Localized "Nov 12, 2:30 PM" style (month, day, hour in the user's 12/24 h preference).
    static func dateTime(_ date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }

    /// Compact timestamp with a fixed width for tables ("Nov 12 14:30").
    static func tableTime(_ date: Date) -> String {
        tableTimeFormatter.string(from: date)
    }

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("MMMdjjmm")
        return f
    }()

    private static let tableTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MMM dd HH:mm"
        return f
    }()

    static func ledColor(_ color: LEDColor) -> String {
        switch color {
        case .system: return "System controlled"
        case .off: return "Off"
        case .green: return "Green"
        case .orange: return "Orange"
        case .orangeBlinkSlow: return "Orange, blinking slowly"
        case .orangeBlinkFast: return "Orange, blinking fast"
        }
    }

    static func lowPowerPolicy(_ config: ChargeConfig) -> String {
        switch config.lowPowerMode {
        case .onBatteryBelowThreshold: return "On battery below \(config.lowPowerThreshold)%"
        default: return config.lowPowerMode.title
        }
    }

    private static let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]

    /// Calendar weekdays (1 = Sunday) → "Every day" / "Weekdays" / "Weekends" / "Mon Wed Fri".
    static func weekdays(_ days: Set<Int>) -> String {
        let valid = days.filter { (1...7).contains($0) }
        if valid.isEmpty || valid.count == 7 { return "Every day" }
        if valid == [2, 3, 4, 5, 6] { return "Weekdays" }
        if valid == [1, 7] { return "Weekends" }
        // Start the week on Monday for readability.
        let order = [2, 3, 4, 5, 6, 7, 1]
        return order.filter(valid.contains).map { weekdayNames[$0 - 1] }.joined(separator: " ")
    }

    static func scheduleAction(_ entry: ScheduleEntry) -> String {
        switch entry.action {
        case .setLimit: return "Set charge limit to \(entry.value)%"
        case .pauseCharging: return "Pause charging for \(duration(minutes: entry.value))"
        default: return entry.action.title
        }
    }

    static func calibration(_ calibration: CalibrationState) -> String {
        "Step \(calibration.step.index) of \(CalibrationStep.allCases.count): \(calibration.step.title)"
    }

    static func chargingScheme(_ scheme: ChargingKeyScheme) -> String {
        switch scheme {
        case .chte: return "CHTE"
        case .ch0bch0c: return "CH0B/CH0C"
        case .adapterOnly: return "adapter mode"
        case .none: return "not supported"
        }
    }

    static func adapterScheme(_ scheme: AdapterKeyScheme) -> String {
        switch scheme {
        case .chie: return "CHIE"
        case .ch0i: return "CH0I"
        case .none: return "not supported"
        }
    }

    /// One-line hardware summary, e.g. "Mac17,2 · charge limit via CHTE · discharge via CHIE · MagSafe LED".
    /// - Parameter bypass: Bypass holds the limit, whatever the firmware's keys would do.
    static func capabilities(_ caps: HardwareCapabilities, bypass: Bool = false) -> String {
        var parts: [String] = []
        if !caps.modelIdentifier.isEmpty { parts.append(caps.modelIdentifier) }
        if bypass, caps.limitsViaAdapter {
            parts.append("charge limit via macOS (Bypass)")
        } else {
            parts.append(caps.supportsChargeLimit ? "charge limit via \(chargingScheme(caps.chargingScheme))" : "no charge-limit keys")
        }
        parts.append(caps.supportsDischarge ? "discharge via \(adapterScheme(caps.adapterScheme))" : "no discharge key")
        parts.append(caps.hasMagSafeLED ? "MagSafe LED" : "no MagSafe LED")
        if !caps.isAppleSilicon { parts.append("Intel") }
        return parts.joined(separator: " · ")
    }
}
