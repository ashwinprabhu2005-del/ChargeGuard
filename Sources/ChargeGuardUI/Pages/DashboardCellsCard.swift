import SwiftUI
import ChargeGuardShared

/// Per-cell voltages reported by the battery's gas gauge, with the spread between the
/// highest and lowest cell (a large spread hints at an ageing or unbalanced pack).
struct DashboardCellsCard: View {
    let cellsmV: [Int]
    /// Pack voltage (V), shown for context under the cells.
    var packVoltage: Double = 0

    private var footnote: String {
        let avg = Double(cellsmV.reduce(0, +)) / Double(max(cellsmV.count, 1)) / 1000
        var text = String(format: "Average %.3f V per cell", avg)
        if packVoltage > 0 { text += String(format: " · pack %.2f V", packVoltage) }
        return text + ". A spread above ~50 mV can point to an ageing pack."
    }

    /// Voltage window used for the small level bars (typical Li-ion cell range).
    private static let barRange: ClosedRange<Double> = 3300...4400

    private var spread: Int {
        guard let lo = cellsmV.min(), let hi = cellsmV.max() else { return 0 }
        return hi - lo
    }

    private var balance: (text: String, tint: Color) {
        switch spread {
        case ...20: return ("Well balanced", .green)
        case ...50: return ("Slightly uneven", .orange)
        default: return ("Unbalanced", .red)
        }
    }

    var body: some View {
        CGCard {
            CGCardHeader("Cell Voltages", symbol: "square.stack.3d.up") {
                if !cellsmV.isEmpty {
                    HStack(spacing: 6) {
                        CGStatusDot(balance.tint)
                        Text("\(balance.text) · spread \(spread) mV")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if cellsmV.isEmpty {
                Text("This battery does not report individual cell voltages.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 10) {
                    ForEach(Array(cellsmV.enumerated()), id: \.offset) { index, mV in
                        cell(index: index, mV: mV)
                    }
                }
                Text(footnote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func cell(index: Int, mV: Int) -> some View {
        let r = Self.barRange
        let fraction = min(max((Double(mV) - r.lowerBound) / (r.upperBound - r.lowerBound), 0), 1)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Cell \(index + 1)").font(.caption).foregroundStyle(.secondary)
            Text(String(format: "%.3f V", Double(mV) / 1000))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.green.opacity(0.15))
                    Capsule().fill(Color.green).frame(width: max(geo.size.width * fraction, 4))
                }
            }
            .frame(height: 4)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
        .accessibilityElement(children: .combine)
    }
}
