import SwiftUI
import ChargeGuardShared

/// Large circular battery gauge: a ring filled to the battery level in the mode colour,
/// a tick mark on the ring at the charge limit, and the percentage in the middle.
struct DashboardBatteryGauge: View {
    let percent: Int
    /// Charge limit to mark on the ring (nil = no limit / control off).
    let limit: Int?
    let tint: Color
    let symbol: String
    let caption: String?
    var diameter: CGFloat = 188
    var lineWidth: CGFloat = 16

    @Environment(\.colorScheme) private var colorScheme

    private var fraction: Double { min(max(Double(percent) / 100, 0), 1) }

    var body: some View {
        ZStack {
            ring
            if let limit, limit < 100 { limitTick(limit) }
            center
        }
        .frame(width: diameter, height: diameter)
        .animation(.smooth(duration: 0.6), value: percent)
        .animation(.smooth(duration: 0.4), value: limit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery \(percent) percent")
        .accessibilityValue(limit.map { $0 < 100 ? "Charge limit \($0) percent" : "No charge limit" } ?? "")
    }

    private var ring: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(colorScheme == .dark ? 0.16 : 0.13), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(
                    AngularGradient(colors: [tint.opacity(0.55), tint],
                                    center: .center,
                                    startAngle: .degrees(0),
                                    endAngle: .degrees(max(360 * fraction, 1))),
                    style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                )
                // Start at 12 o'clock and run clockwise.
                .rotationEffect(.degrees(-90))
        }
        .padding(lineWidth / 2)
    }

    /// A short bar across the ring at the limit position. It is drawn at 12 o'clock and
    /// rotated around the gauge centre: `.offset` does not move the view's layout frame,
    /// so the rotation pivots on the ZStack centre rather than on the tick itself.
    private func limitTick(_ limit: Int) -> some View {
        let radius = (diameter - lineWidth) / 2
        let surface = colorScheme == .dark ? Color(white: 0.16) : Color.white
        return RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(Color.primary)
            .frame(width: 4, height: lineWidth + 10)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(surface)
                    .padding(-2)
            )
            .offset(y: -radius)
            .rotationEffect(.degrees(Double(limit) / 100 * 360))
    }

    private var center: some View {
        VStack(spacing: 2) {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(tint)
                .contentTransition(.symbolEffect(.replace))
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text("\(percent)")
                    .font(.system(size: 52, weight: .semibold))
                    .contentTransition(.numericText(value: Double(percent)))
                Text("%")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }
}
