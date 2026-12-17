import SwiftUI
import ChargeGuardShared

/// Charge limit (number field + stepper + slider + presets), hardware-percentage and
/// automatic-discharge switches.
struct ChargeControlLimitCard: View {
    @Bindable var model: AppModel
    /// Slider value while dragging; nil when idle. The limit is only sent on release, so a
    /// slow drag doesn't push (and act on) every value it passes.
    @State private var draftLimit: Double?

    private var shownLimit: Int { draftLimit.map { Int($0.rounded()) } ?? model.config.chargeLimit }

    private var limitRange: ClosedRange<Int> { CGConstants.minimumChargeLimit...CGConstants.maximumChargeLimit }

    private var limit: Binding<Int> {
        Binding(get: { shownLimit },
                set: { model.setChargeLimit(min(max($0, limitRange.lowerBound), limitRange.upperBound)) })
    }

    /// Slider binding: continuous movement, rounded to whole percents. (`step:` would
    /// draw 81 tick marks on macOS.) Keyboard changes (no drag session) apply at once.
    private var sliderValue: Binding<Double> {
        Binding(get: { draftLimit ?? Double(model.config.chargeLimit) },
                set: { newValue in
                    let rounded = newValue.rounded()
                    if draftLimit != nil {
                        draftLimit = rounded
                    } else if Int(rounded) != model.config.chargeLimit {
                        model.setChargeLimit(Int(rounded))
                    }
                })
    }

    private func sliderEditingChanged(_ editing: Bool) {
        if editing {
            draftLimit = Double(model.config.chargeLimit)
        } else {
            if let draft = draftLimit { model.setChargeLimit(Int(draft.rounded())) }
            draftLimit = nil
        }
    }

    private var limitSubtitle: String {
        if draftLimit != nil { return "Release to set the limit to \(shownLimit)%." }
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
                       in: Double(limitRange.lowerBound)...Double(limitRange.upperBound),
                       onEditingChanged: sliderEditingChanged)
                    .accessibilityLabel("Charge limit")
                    .accessibilityValue("\(shownLimit) percent")
                Text("\(limitRange.upperBound)%").font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            .padding(.leading, 34)

            if !presets.isEmpty {
                // Narrow windows: drop the label, then wrap the chips into rows of three.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        Text("Presets").font(.callout).foregroundStyle(.secondary).fixedSize()
                        presetChips
                    }
                    presetChips
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(64), spacing: 8, alignment: .leading), count: 3),
                              alignment: .leading, spacing: 8) {
                        ForEach(presets, id: \.self) { value in
                            CGChoiceChips([value], selection: model.config.chargeLimit, label: { "\($0)%" }) {
                                model.setChargeLimit($0)
                            }
                        }
                    }
                }
                .padding(.leading, 34)
            }

            if model.capabilities.limitsViaAdapter && !model.config.bypassActive {
                CGNoteBox("This macOS version no longer lets apps stop charging directly, so ChargeGuard holds the limit another way: at the limit it switches the Mac to battery power (the charger stays plugged in), and turns the charger back on a few percent lower. The battery stays in that band instead of charging to 100%. While the Mac sleeps, or the lid is closed, the charger stays on. Turn on Bypass below to let the battery rest at the limit instead.",
                          title: "How the limit works on this Mac", symbol: "arrow.triangle.2.circlepath")
                    .padding(.leading, 34)
            }

            CGRowDivider(inset: 34)

            ToggleRow("Decide Using Hardware Percentage", symbol: "cpu",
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
        return "Stop charging by the battery's own gauge (now \(hw)%) instead of the percentage macOS shows (\(model.battery.percent)%). The two often differ by a few points near full. Which number ChargeGuard displays is set in Other › Show Hardware Percentage."
    }

    private var presetChips: some View {
        CGChoiceChips(presets, selection: model.config.chargeLimit, label: { "\($0)%" }) {
            model.setChargeLimit($0)
        }
        .fixedSize()
    }

    private var dischargeSubtitle: String {
        guard model.capabilities.supportsDischarge else {
            return "Not available on this Mac: its firmware offers no way to switch off the power adapter input."
        }
        if model.bypassInForce {
            return "Not used while Bypass is on: macOS itself brings the battery down to the limit."
        }
        return "When plugged in above the limit (for example after a Top Up), the Mac runs from its battery until it is back at the limit, even though the adapter stays plugged in."
    }
}
