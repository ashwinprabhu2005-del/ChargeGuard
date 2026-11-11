import SwiftUI
import ChargeGuardShared

/// Charge limit (number field + stepper + slider + presets), hardware-percentage and
/// automatic-discharge switches.
struct ChargeControlLimitCard: View {
    @Bindable var model: AppModel

    private var limitRange: ClosedRange<Int> { CGConstants.minimumChargeLimit...CGConstants.maximumChargeLimit }

    private var limit: Binding<Int> {
        Binding(get: { model.config.chargeLimit },
                set: { model.setChargeLimit(min(max($0, limitRange.lowerBound), limitRange.upperBound)) })
    }

    /// Slider binding: continuous movement, rounded to whole percents. (`step:` would
    /// draw 81 tick marks on macOS.)
    private var sliderValue: Binding<Double> {
        Binding(get: { Double(model.config.chargeLimit) },
                set: { model.setChargeLimit(Int($0.rounded())) })
    }

    private var limitSubtitle: String {
        let l = model.config.chargeLimit
        if l >= 100 { return "No limit — the battery charges to full like it normally would." }
        return "Charging stops at \(l)% and the battery holds there while the Mac stays plugged in."
    }

    private var presets: [Int] {
        Array(Set(model.prefs.limitPresets.filter { limitRange.contains($0) })).sorted()
    }

    var body: some View {
        CGCard {
            SettingRow("Stop charging at", symbol: "battery.75percent", subtitle: limitSubtitle) {
                HStack(spacing: 6) {
                    TextField("Limit", value: limit, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .frame(width: 52)
                        .accessibilityLabel("Charge limit percent")
                    Text("%").foregroundStyle(.secondary)
                    Stepper("Charge limit", value: limit, in: limitRange)
                        .labelsHidden()
                }
            }

            HStack(spacing: 10) {
                Text("\(limitRange.lowerBound)%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Slider(value: sliderValue,
                       in: Double(limitRange.lowerBound)...Double(limitRange.upperBound))
                    .accessibilityLabel("Charge limit")
                    .accessibilityValue("\(model.config.chargeLimit) percent")
                Text("\(limitRange.upperBound)%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.leading, 34)

            if !presets.isEmpty {
                HStack(spacing: 10) {
                    Text("Presets").font(.callout).foregroundStyle(.secondary)
                    CGChoiceChips(presets, selection: model.config.chargeLimit, label: { "\($0)%" }) {
                        model.setChargeLimit($0)
                    }
                }
                .padding(.leading, 34)
            }

            CGRowDivider(inset: 34)

            ToggleRow("Use Hardware Percentage", symbol: "cpu",
                      subtitle: hardwareSubtitle,
                      isOn: model.chargeConfigBinding(\.useHardwarePercentage))

            CGRowDivider(inset: 34)

            ToggleRow("Automatic Discharge", symbol: "arrow.down.circle",
                      subtitle: dischargeSubtitle,
                      isOn: model.chargeConfigBinding(\.automaticDischarge),
                      disabled: !model.capabilities.supportsDischarge)
        }
    }

    private var hardwareSubtitle: String {
        let hw = String(format: "%.1f", model.battery.hardwarePercent)
        return "Decide with the battery's own gauge (now \(hw)%) instead of the percentage macOS shows (\(model.battery.percent)%). The two often differ by a few points near full."
    }

    private var dischargeSubtitle: String {
        guard model.capabilities.supportsDischarge else {
            return "Not available on this Mac: its firmware offers no way to switch off the power adapter input."
        }
        return "When plugged in above the limit (for example after a Top Up), the Mac runs from its battery until it is back at the limit, even though the adapter stays plugged in."
    }
}
