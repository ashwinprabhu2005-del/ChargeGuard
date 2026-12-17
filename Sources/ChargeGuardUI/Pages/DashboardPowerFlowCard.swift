import SwiftUI
import ChargeGuardShared

/// Where the power goes right now: adapter → system → battery (or battery → system
/// while discharging), with the measured watts on each link.
struct DashboardPowerFlowCard: View {
    let model: AppModel

    private var b: BatterySnapshot { model.battery }
    private var plugged: Bool { b.adapterPhysicallyConnected || b.externalConnected }
    /// Adapter input as measured; nil when the Mac does not report it.
    private var adapterIn: Double? { plugged ? b.adapterPowerInW : nil }
    private var adapterFlows: Bool { (adapterIn ?? 0) > 0.3 && model.helperStatus?.adapterEnabled != false }
    /// Battery power below this is noise (gas-gauge jitter while holding at the limit).
    private let idleThreshold = 0.3

    private var batteryDirection: DashboardFlowConnector.Direction {
        if b.batteryPowerW > idleThreshold { return .forward }      // system → battery (charging)
        if b.batteryPowerW < -idleThreshold { return .backward }    // battery → system
        return .idle
    }

    var body: some View {
        CGCard {
            CGCardHeader("Power Flow", symbol: "point.3.connected.trianglepath.dotted") {
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 0) {
                DashboardFlowNode(symbol: plugged ? "powerplug.fill" : "powerplug",
                                  title: "Adapter",
                                  value: adapterIn.map { DashboardFormat.watts($0) } ?? (plugged ? "—" : "Unplugged"),
                                  detail: adapterDetail,
                                  tint: .teal, active: adapterFlows)
                DashboardFlowConnector(direction: adapterFlows ? .forward : .idle,
                                       label: adapterFlows ? adapterIn.map { DashboardFormat.watts($0) } : nil,
                                       tint: .teal)
                DashboardFlowNode(symbol: "laptopcomputer",
                                  title: "System",
                                  value: b.systemPowerW.map { DashboardFormat.watts($0) } ?? "—",
                                  detail: "Mac power draw",
                                  tint: .blue, active: true)
                DashboardFlowConnector(direction: batteryDirection,
                                       label: batteryDirection == .idle ? nil : DashboardFormat.watts(abs(b.batteryPowerW)),
                                       tint: batteryDirection == .backward ? .orange : .green)
                DashboardFlowNode(symbol: batterySymbol,
                                  title: "Battery",
                                  value: DashboardFormat.watts(b.batteryPowerW, signed: true),
                                  detail: batteryDetail,
                                  tint: batteryDirection == .backward ? .orange : .green,
                                  active: batteryDirection != .idle)
            }
            .accessibilityElement(children: .contain)
        }
    }

    private var summary: String {
        switch batteryDirection {
        case .forward: return "Charging the battery"
        case .backward:
            guard plugged else { return "Running from the battery" }
            // A charger that falls short still delivers its share.
            return (adapterIn ?? 0) >= 1 && model.mode == .weakAdapter ? "The adapter and the battery are powering the Mac"
                                                                    : "Running from the battery while plugged in"
        case .idle: return plugged ? "Powered by the adapter, battery idle" : "Battery idle"
        }
    }

    private var adapterDetail: String {
        guard plugged else { return "Not connected" }
        if model.helperStatus?.adapterEnabled == false { return "Input paused" }
        if let w = b.adapter?.watts { return "\(w) W rated" }
        return "Connected"
    }

    private var batteryDetail: String {
        switch batteryDirection {
        case .forward: return "Charging"
        case .backward: return "Discharging"
        case .idle: return "Idle"
        }
    }

    private var batterySymbol: String {
        switch model.displayPercent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

/// One endpoint in the power-flow diagram.
struct DashboardFlowNode: View {
    let symbol: String
    let title: String
    let value: String
    let detail: String
    let tint: Color
    let active: Bool

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(active ? tint : Color.secondary)
                .frame(width: 52, height: 52)
                .background(Circle().fill((active ? tint : Color.secondary).opacity(0.13)))
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.8)
            Text(detail).font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(minWidth: 92)
        .accessibilityElement(children: .combine)
    }
}

/// Arrowed link between two nodes. Static on purpose: a continuously animated flow
/// would cost energy in an app whose job is to save battery.
struct DashboardFlowConnector: View {
    enum Direction { case forward, backward, idle }
    let direction: Direction
    let label: String?
    let tint: Color

    var body: some View {
        // Label row (18 pt) + line row (16 pt): the line's centre sits 26 pt from the top,
        // level with the centre of the 52 pt node icons (rows are top-aligned).
        VStack(spacing: 0) {
            Text(label ?? " ")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(height: 18, alignment: .bottom)
            HStack(spacing: 0) {
                if direction == .backward { arrowHead(pointing: "chevron.left") }
                Capsule()
                    .fill(lineStyle)
                    .frame(height: 3)
                if direction == .forward { arrowHead(pointing: "chevron.right") }
            }
            .frame(height: 16)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 6)
        .accessibilityHidden(true)
    }

    private var lineStyle: AnyShapeStyle {
        switch direction {
        case .idle:
            return AnyShapeStyle(Color.secondary.opacity(0.25))
        case .forward:
            return AnyShapeStyle(LinearGradient(colors: [tint.opacity(0.35), tint], startPoint: .leading, endPoint: .trailing))
        case .backward:
            return AnyShapeStyle(LinearGradient(colors: [tint, tint.opacity(0.35)], startPoint: .leading, endPoint: .trailing))
        }
    }

    private func arrowHead(pointing symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .heavy))
            .foregroundStyle(tint)
            .padding(direction == .forward ? .leading : .trailing, -3)
    }
}
