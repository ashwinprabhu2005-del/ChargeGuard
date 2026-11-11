import SwiftUI
import ChargeGuardShared

/// MagSafe LED settings (all stored in the helper's `ChargeConfig`).
///
/// The LED is driven through the SMC key `ACLC`. Only "Always On" (`.chargeAware`) lets
/// ChargeGuard pick colours, so "Indicate Charge Limit" and "Blink Orange during Discharge"
/// only apply in that mode. "Off while Sleeping" is honoured whenever ChargeGuard (not
/// macOS) controls the LED.
struct OtherMagSafeLEDCard: View {
    @Bindable var model: AppModel

    private var hasLED: Bool { model.capabilities.hasMagSafeLED }
    private var mode: MagSafeLEDMode { model.config.ledMode }
    private var chargeAware: Bool { mode == .chargeAware }

    var body: some View {
        CGCard {
            if !hasLED {
                PBNote(text: "This Mac has no MagSafe LED that ChargeGuard can control, so these settings have no effect.",
                       symbol: "exclamationmark.triangle.fill", tint: .orange)
                PBDivider()
            }

            Group {
                SettingRow("LED Setting", symbol: "lightbulb", subtitle: modeExplanation) {
                    Picker("LED Setting", selection: PBBinding.config(model, \.ledMode)) {
                        ForEach(MagSafeLEDMode.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }

                if chargeAware { legend }

                PBDivider()
                ToggleRow("Indicate Charge Limit", symbol: "checkmark.circle",
                          subtitle: "Green once the limit is reached or charging is paused; orange otherwise.",
                          isOn: PBBinding.config(model, \.ledIndicateChargeLimit), disabled: !chargeAware)
                    .opacity(chargeAware ? 1 : 0.5)
                PBDivider()
                ToggleRow("Blink Orange during Discharge", symbol: "light.beacon.max",
                          subtitle: "A slow orange blink while the Mac runs from its battery with the adapter connected.",
                          isOn: PBBinding.config(model, \.ledBlinkDuringDischarge), disabled: !chargeAware)
                    .opacity(chargeAware ? 1 : 0.5)
                PBDivider()
                ToggleRow("Off while Sleeping", symbol: "moon.zzz",
                          subtitle: "Keeps the LED dark while the Mac sleeps — handy in a bedroom.",
                          isOn: PBBinding.config(model, \.ledOffWhileSleeping), disabled: mode == .system)
                    .opacity(mode == .system ? 0.5 : 1)

                if !chargeAware {
                    PBNote(text: "Choose “Always On” to let ChargeGuard set the LED color.", symbol: "info.circle")
                }
            }
            .disabled(!hasLED)
        }
    }

    private var modeExplanation: String {
        switch mode {
        case .system: return "macOS controls the LED as usual."
        case .alwaysOff: return "The LED stays off, whether charging or not."
        case .chargeAware: return "ChargeGuard sets the color to match what it is doing."
        }
    }

    /// What the LED will show in each situation with the current options.
    private var legend: some View {
        let charging = OtherLEDChip(title: "Charging", color: .orange)
        let atLimit = OtherLEDChip(title: "At limit", color: model.config.ledIndicateChargeLimit ? .green : .orange)
        let discharging = OtherLEDChip(title: model.config.ledBlinkDuringDischarge ? "Discharging (blinks)" : "Discharging",
                                       color: .orange, dashed: model.config.ledBlinkDuringDischarge)
        let unplugged = OtherLEDChip(title: "Unplugged", color: nil)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { charging; atLimit; discharging; unplugged }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { charging; atLimit }
                HStack(spacing: 8) { discharging; unplugged }
            }
        }
        .padding(.leading, 34)
    }
}

/// Small "LED dot + label" capsule for the legend. `color == nil` means off.
private struct OtherLEDChip: View {
    let title: String
    let color: Color?
    var dashed: Bool = false

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().fill(color ?? Color.primary.opacity(0.15))
                if let color { Circle().fill(color).blur(radius: 3).opacity(0.7) }
                if dashed { Circle().strokeBorder(Color.primary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [2, 2])) }
            }
            .frame(width: 10, height: 10)
            Text(title).font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }
}
