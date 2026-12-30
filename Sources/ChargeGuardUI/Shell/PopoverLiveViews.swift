import AppKit
import SwiftUI
import BatteryKit
import UniformTypeIdentifiers

// The popover's live sections: temperature, adapter values and the busiest apps.

/// The rounded panel behind a group of popover rows.
struct PopoverCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }
}

/// Battery temperature with a bar that fills toward the heat limit.
struct PopoverTemperatureRow: View {
    let celsius: Double
    let limit: Double

    static let coldest = 10.0

    /// 0 at 10 °C, 1 at the heat limit.
    static func fraction(celsius: Double, limit: Double) -> Double {
        guard celsius.isFinite, limit > coldest else { return 0 }
        return min(max((celsius - coldest) / (limit - coldest), 0), 1)
    }

    private var tint: Color {
        if celsius >= limit { return .red }
        return celsius >= limit - 4 ? .orange : .green
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "thermometer.medium")
                .foregroundStyle(tint)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 16)
            Text("Temperature").font(.system(size: 12.5, weight: .semibold))
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule().fill(tint)
                        .frame(width: max(geo.size.width * Self.fraction(celsius: celsius, limit: limit), 5))
                }
            }
            .frame(height: 5)
            Text(ShellFormat.temperature(celsius))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .frame(minWidth: 52, alignment: .trailing)
        }
        .help(String(format: "The bar is full at your heat limit, %.0f °C", limit))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery temperature \(ShellFormat.temperature(celsius))")
    }
}

// The views below show live values. The numbers that change nearly every second are painted by
// `LiveText`; SwiftUI itself only reads what changes rarely (temperature, charge direction).

struct PopoverLiveTemperature: View {
    let model: AppModel
    var body: some View {
        PopoverTemperatureRow(celsius: model.liveTemperatureC, limit: model.config.maxTemperatureC)
    }
}

/// Laid out like `PopoverMetric`.
struct PopoverLiveBatteryPower: View {
    let model: AppModel
    var body: some View {
        let flow = model.batteryFlow
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: flow == .draining ? "arrow.up.to.line" : "arrow.down.to.line")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 13)
                LiveText(size: 13, alignment: .left) { ShellFormat.signedWatts(model.liveBatteryPowerW) }
                    .frame(height: 16)
            }
            Text(flow.title)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, 17)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PopoverLiveAdapterMetric: View {
    let model: AppModel
    var body: some View {
        PopoverMetric(symbol: "powerplug", value: model.liveAdapterPowerW.map(ShellFormat.watts) ?? "—",
                      caption: "Adapter")
    }
}

struct PopoverLiveAdapterValues: View {
    let model: AppModel
    var body: some View {
        row("Power") { ShellFormat.adapterPower(model.liveAdapterPowerW, rated: model.battery.adapter?.watts) }
        row("Current") { ShellFormat.current(model.live?.adapterCurrentA) }
        row("Voltage") { ShellFormat.voltage(model.live?.adapterVoltageV ?? model.battery.adapter?.voltageV) }
    }

    private func row(_ title: String, _ value: @escaping @MainActor () -> String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 12)).foregroundStyle(.secondary)
            LiveText(text: value)
        }
        .padding(.leading, 24)
    }
}

/// The busiest apps right now, by CPU, GPU or both.
struct PopoverAppUsageCard: View {
    @Bindable var model: AppModel

    var body: some View {
        PopoverCard {
            HStack {
                Text("Apps Using Power").font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Picker("Show", selection: $model.prefs.popoverAppColumns) {
                    ForEach(AppUsageColumns.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
                .labelsHidden()
                .fixedSize()
            }
            .help("CPU: 100% is one full processor core. GPU: 100% is the whole graphics processor. Same as in Activity Monitor.")
            PopoverAppUsageList(model: model)
        }
    }
}

/// Always the same height, so the popover does not jump as apps come and go.
private struct PopoverAppUsageList: View {
    let model: AppModel

    var body: some View {
        let columns = model.prefs.popoverAppColumns
        VStack(spacing: 3) {
            HStack(spacing: PopoverAppUsageRows.columnSpacing) {
                Text("App")
                Spacer(minLength: 8)
                if columns.showsCPU { Text("CPU").frame(width: PopoverAppUsageRows.columnWidth, alignment: .trailing) }
                if columns.showsGPU { Text("GPU").frame(width: PopoverAppUsageRows.columnWidth, alignment: .trailing) }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            PopoverAppUsageRows(model: model, columns: columns)
                .frame(height: PopoverAppUsageRows.height)
        }
    }
}

/// Icons drawn once at the size the list shows them, instead of scaling a full app icon on
/// every update.
@MainActor
enum PopoverAppIcon {
    private static var cache: [String: CGImage] = [:]
    /// What Finder shows for a command-line program: these processes have no icon of their own.
    private static let tool = small(NSWorkspace.shared.icon(for: .unixExecutable))

    static func icon(for app: AppUsage) -> CGImage? {
        guard let bundle = app.bundlePath else { return tool }
        if let known = cache[bundle] { return known }
        let icon = small(EnergyAppIconCache.icon(for: bundle))
        cache[bundle] = icon
        return icon
    }

    /// 16 pt at Retina scale.
    private static func small(_ icon: NSImage) -> CGImage? {
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        bitmap.size = NSSize(width: 16, height: 16)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSGraphicsContext.current?.imageInterpolation = .high
        icon.draw(in: NSRect(x: 0, y: 0, width: 16, height: 16))
        return bitmap.cgImage
    }
}
