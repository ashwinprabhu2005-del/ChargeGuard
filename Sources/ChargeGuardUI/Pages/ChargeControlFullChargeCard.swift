import SwiftUI
import ChargeGuardShared

/// macOS charges to 100% over any limit when it hasn't measured the battery for a few days. This
/// switch stores the hidden macOS setting that stops that (see `GaugeCheckKeys`); the helper does
/// the writing and says whether a restart is still needed.
struct ChargeControlFullChargeCard: View {
    @Bindable var model: AppModel

    private var status: FullChargeSkipStatus? { model.helperStatus?.fullChargeSkip }

    private var toggle: Binding<Bool> {
        Binding(get: { model.config.skipMacOSFullCharges }, set: { model.setSkipMacOSFullCharges($0) })
    }

    var body: some View {
        CGCard {
            ToggleRow("Skip macOS's full charges", symbol: "battery.100percent",
                      subtitle: Self.subtitle(config: model.config, status: status),
                      help: "macOS now and then charges to 100% over any limit to re-measure the battery.",
                      isOn: toggle, disabled: status == nil && !model.config.skipMacOSFullCharges)

            if model.config.skipMacOSFullCharges {
                CGNoteBox("This uses a hidden macOS setting. The battery percentage may be a little less accurate, and a macOS update may stop honoring it. macOS may still charge fully if the battery hasn't been full for three weeks. Switch it off and restart to undo it.",
                          title: "Good to know", symbol: "info.circle", tint: .secondary)
                    .padding(.leading, 34)
            }

            if let problem = status?.problem {
                CGNoteBox(problem, symbol: "exclamationmark.triangle.fill", tint: .orange)
                    .padding(.leading, 34)
            }
        }
    }

    /// Pure, so it can be tested.
    static func subtitle(config: ChargeConfig, status: FullChargeSkipStatus?) -> String {
        guard let status else { return "Update the helper in Settings to use this." }
        if config.skipMacOSFullCharges && !config.skipsMacOSFullCharges {
            return "Needs charge control on and a limit below 100%."
        }
        // The helper hasn't written the change yet.
        if config.skipsMacOSFullCharges != status.stored && status.problem == nil { return "One moment…" }
        if status.needsRestart {
            return status.stored ? "On. Restart your Mac once for it to take effect."
                                 : "Off. Restart your Mac once to undo it."
        }
        return status.stored ? "On. macOS no longer charges to 100% every few days."
                             : "Stop macOS charging to 100% when it hasn't measured the battery for a few days."
    }
}
