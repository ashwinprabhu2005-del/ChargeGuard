import SwiftUI
import ChargeGuardShared

/// Heat protection switch, the temperature threshold and an explanation.
struct ChargeControlHeatCard: View {
    @Bindable var model: AppModel

    /// Range offered in the UI (the helper accepts 25…50 °C; this is the useful part).
    static let temperatureRange = 30...45
    /// Charging resumes once the battery has cooled this much below the threshold
    /// (hysteresis in the charge controller, so it does not flip on and off).
    static let hysteresis = 2

    private var on: Bool { model.config.heatProtection }
    private var maxTemp: Int { Int(model.config.maxTemperatureC.rounded()) }
    private var heatHold: Bool { model.helperStatus?.state.heatHold ?? false }

    private var threshold: Binding<Int> {
        Binding(get: { maxTemp },
                set: { v in model.updateConfig { $0.maxTemperatureC = Double(v) } })
    }

    var body: some View {
        CGCard {
            ToggleRow("Heat Protection", symbol: "thermometer.sun",
                      help: "Charging a warm battery wears it more than charging a cool one. Heat protection pauses charging while the battery is hot.",
                      isOn: model.chargeConfigBinding(\.heatProtection))

            CGRowDivider(inset: 34)

            SettingRow("Maximum temperature", symbol: "thermometer.high") {
                HStack(spacing: 8) {
                    Text("\(maxTemp) °C")
                        .monospacedDigit()
                        .frame(minWidth: 48, alignment: .trailing)
                    Stepper("Maximum temperature", value: threshold, in: Self.temperatureRange)
                        .labelsHidden()
                }
            }
            .disabled(!on)
            .opacity(on ? 1 : 0.55)

            if on && heatHold {
                CGNoteBox("The battery is warm, so charging is paused right now. It resumes automatically once it cools down.",
                          symbol: "flame.fill", tint: CGTheme.heat)
                    .transition(.opacity)
            }

            CGNoteBox(note, symbol: on ? "thermometer.medium" : "info.circle", tint: on ? CGTheme.heat : .secondary)
        }
        .animation(.smooth(duration: 0.25), value: on)
    }

    private var note: String {
        guard on else { return "Heat protection deactivated." }
        if model.bypassInForce {
            return "Not used while Bypass is on (calibration keeps it): pausing a charge would mean running the Mac on its battery. macOS manages the charging temperature itself."
        }
        let now = String(format: "%.1f", model.battery.temperatureC)
        return "Charging pauses while the battery is at \(maxTemp) °C or warmer and resumes once it has cooled to \(maxTemp - Self.hysteresis) °C. The battery is \(now) °C right now."
    }
}
