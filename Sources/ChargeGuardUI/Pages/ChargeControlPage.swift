import SwiftUI
import ChargeGuardShared

/// Charge limit and the behaviours built on it: automatic discharge, sailing, heat
/// protection, hardware percentage, pausing, and the calibration routine.
public struct ChargeControlPage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }

    public var body: some View {
        PageScaffold {
            CGPageHeader("Charge Control",
                         subtitle: "Choose how far your Mac charges and how the battery is held there.",
                         symbol: SidebarPage.chargeControl.symbol)
            HelperRequiredBanner(model: model)
            if model.isHelperReady && !model.config.controlEnabled {
                ChargeControlOffNotice(model: model)
            }

            Group {
                CGSection("Charge Limit", symbol: "target",
                          help: "Lithium-ion batteries age fastest when kept full. Holding the charge lower — 80% is a good everyday value — noticeably slows that wear.") {
                    ChargeControlLimitCard(model: model)
                    if model.capabilities.limitsViaAdapter {
                        ChargeControlBypassCard(model: model)
                        ChargeControlFullChargeCard(model: model)
                    }
                }

                CGSection("Charging Behavior", symbol: "slider.horizontal.3") {
                    ChargeControlSailingCard(model: model)
                    ChargeControlHeatCard(model: model)
                    ChargeControlPauseCard(model: model)
                }
            }
            .disabled(!model.isHelperReady)

            CGSection("Calibration", symbol: "gauge.with.dots.needle.33percent",
                      help: "Calibration runs one full cycle so the battery's fuel gauge can re-learn its true capacity. Doing it every few months keeps the percentage accurate.") {
                ChargeControlCalibrationCard(model: model)
            }
        }
    }
}

/// Shown when the master switch is off: settings can still be edited but do nothing.
struct ChargeControlOffNotice: View {
    let model: AppModel

    var body: some View {
        CGCard(padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: "power")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Charge control is off").font(.body.weight(.semibold))
                    Text("macOS manages charging right now. Your settings below apply as soon as you turn it back on.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button("Turn On") { model.perform(.enableControl) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
