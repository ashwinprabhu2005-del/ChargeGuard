import SwiftUI
import ChargeGuardShared

/// State of the root helper: connection, version, what it has applied to the hardware.
struct DashboardHelperCard: View {
    let model: AppModel

    private var connection: (text: String, tint: Color) {
        switch model.helperConnection {
        case .connected: return ("Connected", .green)
        case .outdated(let installed): return ("Update available (\(installed) installed)", .orange)
        case .notInstalled: return ("Not installed", .orange)
        case .error: return ("Not reachable", .red)
        case .unknown: return ("Checking…", .secondary)
        }
    }

    var body: some View {
        CGCard {
            CGCardHeader("Helper", symbol: "lock.shield") {
                HStack(spacing: 6) {
                    CGStatusDot(connection.tint)
                    Text(connection.text).font(.callout).foregroundStyle(.secondary)
                }
            }
            if let status = model.helperStatus {
                details(status)
            } else {
                Text(placeholderText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var placeholderText: String {
        switch model.helperConnection {
        case .error(let message): return message
        case .unknown: return "Waiting for the helper to report its status."
        default: return "Charge limits, discharge, sleep handling and schedules run in a small background helper. Install it from the banner above."
        }
    }

    private func details(_ s: HelperStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                row("Version") {
                    HStack(spacing: 6) {
                        Text(s.helperVersion)
                        if s.dryRun {
                            Text("DRY RUN")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .foregroundStyle(.orange)
                                .background(Capsule().fill(Color.orange.opacity(0.15)))
                        }
                    }
                }
                row("Charging") { stateText(s.chargingEnabled ? "Allowed" : "Inhibited", on: s.chargingEnabled) }
                row("Adapter input") { stateText(s.adapterEnabled ? "Enabled" : "Paused (discharging)", on: s.adapterEnabled) }
                if s.capabilities.hasMagSafeLED {
                    row("MagSafe LED") { Text(DashboardFormat.ledName(s.led)) }
                }
                row("Sleep") { Text(s.sleepPrevented ? "Kept awake by ChargeGuard" : "Normal") }
                row("Updated") { Text(s.updatedAt.formatted(date: .omitted, time: .standard)) }
            }
            .font(.callout)
            if let limit = model.systemChargeLimitBelowFull {
                CGNoteBox("macOS Charge Limit is \(limit)% — set it to 100% in System Settings › Battery so Top Up and calibration can charge to full.",
                          symbol: "exclamationmark.triangle.fill", tint: .orange)
            }
            if let error = s.lastError, !error.isEmpty {
                CGNoteBox(error, symbol: "exclamationmark.triangle.fill", tint: .red)
            }
        }
    }

    private func row<V: View>(_ label: String, @ViewBuilder value: () -> V) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            value()
        }
    }

    private func stateText(_ text: String, on: Bool) -> some View {
        HStack(spacing: 6) {
            CGStatusDot(on ? .green : .orange)
            Text(text)
        }
    }
}
