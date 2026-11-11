import Foundation
import SwiftUI
import ChargeGuardShared

/// Number/duration formatting shared by the dashboard views.
enum DashboardFormat {
    /// "42 min", "3 h", "9 h 01 min".
    static func duration(minutes: Int) -> String {
        guard minutes >= 60 else { return "\(max(minutes, 0)) min" }
        let h = minutes / 60, m = minutes % 60
        return m == 0 ? "\(h) h" : String(format: "%d h %02d min", h, m)
    }

    /// "25.5 W" (or "+25.5 W" / "−4.9 W" when `signed`).
    static func watts(_ value: Double, signed: Bool = false) -> String {
        let magnitude = String(format: "%.1f W", abs(value))
        guard signed else { return value < 0 ? "−" + magnitude : magnitude }
        if abs(value) < 0.05 { return "0.0 W" }
        return (value > 0 ? "+" : "−") + magnitude
    }

    static func temperature(_ celsius: Double) -> String {
        String(format: "%.1f °C", celsius)
    }

    static func milliampHours(_ value: Int) -> String {
        "\(value.formatted(.number.grouping(.automatic))) mAh"
    }

    static func volts(_ value: Double, digits: Int = 2) -> String {
        String(format: "%.\(digits)f V", value)
    }

    static func amps(_ value: Double) -> String {
        let s = String(format: "%.2f A", abs(value))
        if abs(value) < 0.005 { return "0.00 A" }
        return (value > 0 ? "+" : "−") + s
    }

    /// Human name for an LED state as applied by the helper.
    static func ledName(_ led: LEDColor) -> String {
        switch led {
        case .system: return "System"
        case .off: return "Off"
        case .green: return "Green"
        case .orange: return "Orange"
        case .orangeBlinkSlow: return "Orange, blinking"
        case .orangeBlinkFast: return "Orange, fast blink"
        }
    }
}

/// Colour choices specific to the dashboard.
enum DashboardPalette {
    /// Ring colour for the battery gauge. Uses the mode colour, except for the neutral
    /// modes, where the battery level itself decides (red/orange when low).
    static func gaugeTint(mode: ControlMode, percent: Int) -> Color {
        switch mode {
        case .onBattery, .disabled, .unsupported:
            if percent <= 10 { return .red }
            if percent <= 20 { return .orange }
            return .teal
        default:
            return CGTheme.color(for: mode)
        }
    }

    static func temperatureTint(_ celsius: Double, limit: Double?) -> Color {
        let hot = limit ?? 40
        if celsius >= hot { return .red }
        if celsius >= hot - 4 { return .orange }
        return .green
    }

    static func temperatureLabel(_ celsius: Double, limit: Double?) -> String {
        let hot = limit ?? 40
        if celsius >= hot { return "Hot" }
        if celsius >= hot - 4 { return "Warm" }
        if celsius < 10 { return "Cold" }
        return "Normal"
    }

    static func healthTint(_ percent: Double) -> Color {
        if percent >= 80 { return .green }
        if percent >= 70 { return .orange }
        return .red
    }
}
