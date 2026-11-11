import SwiftUI
import ChargeGuardShared

/// Grid of battery facts: health, cycles, temperature, time, electrical values,
/// capacity, adapter and Low Power Mode.
struct DashboardStatGrid: View {
    let model: AppModel

    private var b: BatterySnapshot { model.battery }

    var body: some View {
        CGAdaptiveGrid(minColumnWidth: 190, maxColumns: 4, spacing: 14) {
            health
            cycles
            temperature
            timeRemaining
            electrical
            capacity
            adapter
            lowPower
        }
        .cgCardFillsHeight()
    }

    private var health: some View {
        let value = b.designCapacitymAh > 0 ? String(format: "%.1f%%", b.healthPercent) : "—"
        return StatTile("Health", value: value, symbol: "heart.fill",
                        tint: DashboardPalette.healthTint(b.healthPercent),
                        footnote: b.healthCondition.map { "Condition: \($0)" } ?? "Full-charge vs. design capacity")
    }

    private var cycles: some View {
        let design = max(b.designCycleCount, 1)
        let used = Double(b.cycleCount) / Double(design) * 100
        return StatTile("Cycles", value: "\(b.cycleCount) / \(design)", symbol: "arrow.triangle.2.circlepath",
                        tint: .blue, footnote: String(format: "%.0f%% of rated cycles used", used))
    }

    private var temperature: some View {
        let limit = model.config.heatProtection ? model.config.maxTemperatureC : nil
        let label = DashboardPalette.temperatureLabel(b.temperatureC, limit: limit)
        let footnote = limit.map { "\(label) · protection at \(Int($0)) °C" } ?? label
        return StatTile("Temperature", value: DashboardFormat.temperature(b.temperatureC), symbol: "thermometer.medium",
                        tint: DashboardPalette.temperatureTint(b.temperatureC, limit: limit), footnote: footnote)
    }

    private var timeRemaining: some View {
        let value: String
        let footnote: String
        if b.isCharging, let m = b.timeToFullMinutes, m > 0 {
            value = DashboardFormat.duration(minutes: m)
            footnote = "Until fully charged"
        } else if !b.externalConnected, let m = b.timeToEmptyMinutes, m > 0 {
            value = DashboardFormat.duration(minutes: m)
            footnote = "Until empty at current use"
        } else if b.externalConnected {
            value = "—"
            footnote = b.fullyCharged ? "Fully charged" : "Not charging"
        } else {
            value = "—"
            footnote = "Calculating…"
        }
        return StatTile("Time Remaining", value: value, symbol: "hourglass", tint: .indigo, footnote: footnote)
    }

    private var electrical: some View {
        StatTile("Voltage / Current", value: DashboardFormat.volts(b.voltageV), symbol: "bolt.fill", tint: .yellow,
                 footnote: "\(DashboardFormat.amps(b.amperageA)) · \(DashboardFormat.watts(b.batteryPowerW, signed: true))")
    }

    private var capacity: some View {
        StatTile("Capacity", value: DashboardFormat.milliampHours(b.currentCapacitymAh), symbol: "battery.100percent",
                 tint: .green,
                 footnote: "Max \(b.maxCapacitymAh.formatted()) · Design \(b.designCapacitymAh.formatted()) mAh")
    }

    @ViewBuilder private var adapter: some View {
        if b.adapterPhysicallyConnected || b.externalConnected {
            let watts = b.adapter?.watts.map { "\($0) W" } ?? "Connected"
            StatTile("Adapter", value: watts, symbol: "powerplug.fill", tint: .teal,
                     footnote: b.adapter?.name ?? b.adapter?.manufacturer ?? "Power adapter")
        } else {
            StatTile("Adapter", value: "None", symbol: "powerplug", tint: .gray, footnote: "Not connected")
        }
    }

    private var lowPower: some View {
        let on = model.helperStatus?.lowPowerModeEnabled ?? b.lowPowerModeEnabled
        let policy = model.config.lowPowerMode
        let footnote = policy == .unmanaged ? "Not managed by ChargeGuard" : "Managed: \(policy.title)"
        return StatTile("Low Power Mode", value: on ? "On" : "Off", symbol: "leaf.fill",
                        tint: on ? .green : .gray, footnote: footnote)
    }
}
