import Foundation
import ChargeGuardShared

/// Human-readable rows for a `BatterySnapshot`.
enum BatteryRenderer {
    static let noBatteryMessage = "No battery information available. This Mac may not have a built-in battery, or macOS did not report it."

    /// Plugged-in / charging state in plain words.
    static func powerState(_ s: BatterySnapshot) -> String {
        if !s.externalConnected && s.adapterPhysicallyConnected {
            // Forced discharge: the adapter is attached but its input is switched off.
            return "Adapter connected, input disabled — running on battery"
        }
        guard s.externalConnected else { return "On battery" }
        if s.isCharging { return "Plugged in, charging" }
        // macOS bringing the battery down to its limit, or a charger that can't keep up.
        if s.batteryPowerW <= -1 { return "Plugged in, using the battery" }
        if s.fullyCharged { return "Plugged in, fully charged" }
        return "Plugged in, not charging"
    }

    static func timeRemaining(_ s: BatterySnapshot) -> (String, String)? {
        if s.isCharging, let minutes = s.timeToFullMinutes, minutes > 0 {
            return ("Time to full", Format.duration(minutes: minutes))
        }
        if !s.externalConnected, let minutes = s.timeToEmptyMinutes, minutes > 0 {
            return ("Time remaining", Format.duration(minutes: minutes))
        }
        return nil
    }

    static func charge(_ s: BatterySnapshot) -> String {
        "\(s.percent)%  (hardware \(Format.percent(s.hardwarePercent)))"
    }

    /// Compact rows for `chargeguard status`.
    static func summaryRows(_ s: BatterySnapshot) -> [(String, String)] {
        guard s.hasBattery else { return [("Status", noBatteryMessage)] }
        var rows: [(String, String)] = [
            ("Charge", charge(s)),
            ("Power", powerState(s)),
        ]
        if let remaining = timeRemaining(s) { rows.append(remaining) }
        rows.append(("Temperature", Format.temperature(s.temperatureC)))
        rows.append(("Battery power", Format.watts(s.batteryPowerW, signed: true)))
        if let adapter = adapterSummary(s) { rows.append(("Adapter", adapter)) }
        rows.append(("Health", health(s)))
        return rows
    }

    /// Rows from the minimal reading the helper reports (used when no local snapshot is available).
    static func readingRows(_ r: BatteryReading) -> [(String, String)] {
        [
            ("Charge", "\(r.percent)%  (hardware \(r.hardwarePercent)%)"),
            ("Power", r.pluggedIn ? (r.isCharging ? "Plugged in, charging" : "Plugged in, not charging") : "On battery"),
            ("Temperature", Format.temperature(r.temperatureC)),
        ]
    }

    static func health(_ s: BatterySnapshot) -> String {
        var text = Format.percent(s.healthPercent)
        if let condition = s.healthCondition, !condition.isEmpty { text += "  (\(condition))" }
        return text
    }

    static func adapterSummary(_ s: BatterySnapshot) -> String? {
        guard s.externalConnected || s.adapterPhysicallyConnected else { return nil }
        var parts: [String] = []
        if let name = s.adapter?.name, !name.isEmpty { parts.append(name) }
        if let watts = s.adapter?.watts, watts > 0 { parts.append("\(watts) W rated") }
        if let input = s.adapterPowerInW { parts.append("drawing \(Format.watts(input))") }
        return parts.isEmpty ? "Connected" : parts.joined(separator: " · ")
    }

    /// Full report for `chargeguard battery`.
    static func report(_ s: BatterySnapshot) -> Report {
        var report = Report()
        report.add("Charge", [
            ("Charge", charge(s)),
            ("State", powerState(s)),
        ] + (timeRemaining(s).map { [$0] } ?? []) + [
            ("Low Power Mode", Format.onOff(s.lowPowerModeEnabled)),
        ])

        var healthRows: [(String, String)] = [("Health", health(s))]
        healthRows.append(("Cycle count", "\(s.cycleCount) of \(s.designCycleCount) design cycles"))
        if s.maxCapacitymAh > 0 {
            var capacity = "\(s.maxCapacitymAh) mAh"
            if s.designCapacitymAh > 0 { capacity += "  (design \(s.designCapacitymAh) mAh)" }
            healthRows.append(("Full capacity", capacity))
        }
        if s.currentCapacitymAh > 0 { healthRows.append(("Remaining", "\(s.currentCapacitymAh) mAh")) }
        if s.nominalCapacitymAh > 0 { healthRows.append(("Nominal capacity", "\(s.nominalCapacitymAh) mAh")) }
        report.add("Health", healthRows)

        var electrical: [(String, String)] = [
            ("Temperature", Format.temperature(s.temperatureC)),
            ("Voltage", Format.volts(s.voltageV)),
            ("Current", Format.amps(s.amperageA) + (s.amperageA > 0 ? "  (into battery)" : s.amperageA < 0 ? "  (out of battery)" : "")),
            ("Battery power", Format.watts(s.batteryPowerW, signed: true)),
        ]
        if let system = s.systemPowerW { electrical.append(("System power", Format.watts(system))) }
        if let input = s.adapterPowerInW { electrical.append(("Adapter input", Format.watts(input))) }
        if !s.cellVoltagesmV.isEmpty {
            electrical.append(("Cell voltages", s.cellVoltagesmV.map { "\($0)" }.joined(separator: " / ") + " mV"))
        }
        report.add("Electrical", electrical)

        if let adapter = s.adapter, s.externalConnected || s.adapterPhysicallyConnected {
            var rows: [(String, String)] = []
            if let name = adapter.name, !name.isEmpty { rows.append(("Name", name)) }
            if let maker = adapter.manufacturer, !maker.isEmpty { rows.append(("Manufacturer", maker)) }
            if let watts = adapter.watts, watts > 0 { rows.append(("Rated power", "\(watts) W")) }
            if let v = adapter.voltageV, let a = adapter.currentA {
                rows.append(("Output", String(format: "%.1f V · %.2f A", v, a)))
            }
            if adapter.isWireless == true { rows.append(("Type", "Wireless")) }
            report.add("Adapter", rows)
        }

        var device: [(String, String)] = []
        if let serial = s.serial, !serial.isEmpty { device.append(("Serial number", serial)) }
        if let gauge = s.deviceName, !gauge.isEmpty { device.append(("Gas gauge", gauge)) }
        device.append(("Read at", Format.time(s.timestamp)))
        report.add("Device", device)
        return report
    }
}
