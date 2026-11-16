import AppKit
import SwiftUI
import ChargeGuardShared

/// Sailing mode switch, its range, a band diagram and an explanation.
struct ChargeControlSailingCard: View {
    @Bindable var model: AppModel

    private var on: Bool { model.config.sailingMode }
    private var limit: Int { model.config.chargeLimit }
    private var lower: Int { model.config.sailingLowerBound }

    private var range: Binding<Int> {
        Binding(get: { model.config.sailingRange },
                set: { v in model.updateConfig { $0.sailingRange = v } })
    }

    var body: some View {
        CGCard {
            ToggleRow("Sailing Mode", symbol: "sailboat",
                      help: "Without sailing, the Mac tops up as soon as the battery dips below the limit, which means many tiny charging sessions. Sailing lets it drift down a few percent first.",
                      isOn: model.chargeConfigBinding(\.sailingMode))

            CGRowDivider(inset: 34)

            SettingRow("Sailing range", symbol: "arrow.down.right.and.arrow.up.left") {
                HStack(spacing: 8) {
                    Text("\(model.config.sailingRange)%")
                        .monospacedDigit()
                        .frame(minWidth: 36, alignment: .trailing)
                    Stepper("Sailing range", value: range, in: 1...20)
                        .labelsHidden()
                }
            }
            .disabled(!on)
            .opacity(on ? 1 : 0.55)

            if on && model.config.hasLimit {
                ChargeControlBandBar(lower: lower, upper: limit, current: model.displayPercent,
                                     tint: CGTheme.paused, label: "Sailing band")
                    .padding(.leading, 34)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            CGNoteBox(note, symbol: on ? "sailboat.fill" : "info.circle", tint: on ? CGTheme.paused : .secondary)
        }
        .animation(.smooth(duration: 0.25), value: on)
    }

    private var note: String {
        if model.capabilities.limitsViaAdapter && model.config.bypassActive {
            return "Sailing doesn’t apply while Bypass is on: macOS holds the battery at the limit and decides when charging resumes."
        }
        guard on else { return "Sailing mode deactivated." }
        guard model.config.hasLimit else {
            return "Sailing mode applies once you set a charge limit below 100%."
        }
        return "Once the battery reaches \(limit)%, it is allowed to drift down to \(lower)% before charging starts again. A few longer charging sessions are gentler on the battery than constant small top-ups."
    }
}

/// Horizontal 0–100 % track with a highlighted band (e.g. sailing range) and a marker
/// for the current battery level.
struct ChargeControlBandBar: View {
    let lower: Int
    let upper: Int
    let current: Int
    let tint: Color
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let w = geo.size.width
                let x: (Int) -> CGFloat = { CGFloat(min(max($0, 0), 100)) / 100 * w }
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.08))
                        .frame(height: 8)
                    Capsule().fill(tint.opacity(0.45))
                        .frame(width: max(x(upper) - x(lower), 6), height: 8)
                        .offset(x: x(lower))
                    // Current battery level.
                    Circle()
                        .fill(Color.primary)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        .offset(x: x(current) - 6)
                }
                .frame(height: 12)
            }
            .frame(height: 12)

            GeometryReader { geo in
                let w = geo.size.width
                let xLower = CGFloat(lower) / 100 * w
                let xUpper = CGFloat(upper) / 100 * w
                ZStack(alignment: .topLeading) {
                    if xUpper - xLower < 44 {
                        // Too close for two labels on narrow windows: one range label.
                        marker("\(lower)–\(upper)%", at: (xLower + xUpper) / 2, width: w, labelWidth: 70)
                    } else {
                        marker("\(lower)%", at: xLower, width: w)
                        marker("\(upper)%", at: xUpper, width: w)
                    }
                }
            }
            .frame(height: 14)

            HStack(spacing: 14) {
                legendDot(tint.opacity(0.45), "\(label)")
                legendDot(.primary, "Battery now (\(current)%)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label) from \(lower) to \(upper) percent. Battery at \(current) percent.")
    }

    /// Label centred under `x`, kept inside the track's bounds.
    private func marker(_ text: String, at x: CGFloat, width: CGFloat, labelWidth: CGFloat = 40) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize()
            .frame(width: labelWidth)
            .offset(x: min(max(x - labelWidth / 2, 0), max(width - labelWidth, 0)))
    }

    private func legendDot(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text)
        }
    }
}
