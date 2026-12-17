import SwiftUI
import ChargeGuardShared

/// Bypass: macOS's own Charge Limit holds the battery at the limit, so the Mac keeps running
/// on the adapter while the battery rests. Only shown on Macs whose firmware has no
/// charging-inhibit key (where the limit is otherwise held by switching to battery power).
struct ChargeControlBypassCard: View {
    @Bindable var model: AppModel

    private var limit: Int { model.config.chargeLimit }
    private var isOn: Bool { model.config.bypassMode }
    private var isHolding: Bool { isOn && model.config.hasLimit }
    private var macOS: MacOSLimitStatus? { model.macOSLimit }
    /// macOS is running the Mac on battery to bring it down to a new, lower limit.
    private var isLowering: Bool {
        isHolding && (model.mode == .lowering || macOS?.verified == true && model.battery.percent >= limit + 2)
    }

    private var bypass: Binding<Bool> {
        Binding(get: { model.config.bypassMode }, set: { model.setBypass($0) })
    }

    /// macOS sees no charger right now (ChargeGuard has the adapter input cut, or the cable is out).
    private var waitingForCharger: Bool { isHolding && macOS?.waitingForCharger == true }

    private var subtitle: String {
        if isHolding && model.macOSChargingToFull {
            return "macOS is charging to 100% to recalibrate the battery. It holds \(limit)% again afterwards."
        }
        if waitingForCharger {
            return model.mode == .discharging
                ? "ChargeGuard is bringing the battery down to \(limit)% (the Mac runs on battery). macOS holds it there once the charger is back."
                : "macOS holds \(limit)% while the charger is connected. It will take over again when the charger is back."
        }
        if isLowering {
            return "macOS is bringing the battery down from \(model.battery.percent)% to \(limit)%. The Mac runs on battery until then."
        }
        if isHolding && model.mode == .weakAdapter {
            return "This charger can't power the Mac by itself right now, so the battery helps. macOS still stops charging at \(limit)%."
        }
        if isHolding {
            if macOS?.problem == nil, macOS?.verified != true { return "Asking macOS to hold \(limit)%…" }
            return "The battery rests at \(limit)% while the Mac runs on adapter power."
        }
        if isOn { return "Needs a limit below 100%." }
        return "Instead of switching to battery power at the limit, macOS holds the battery there and the Mac keeps using the adapter. Works with any limit from 20% to 99%."
    }

    var body: some View {
        CGCard {
            ToggleRow("Bypass — let the battery rest", symbol: "powerplug", subtitle: subtitle,
                      help: "Uses macOS's own Charge Limit (System Settings › Battery) to hold the battery at your limit while the adapter powers the Mac. ChargeGuard's helper sets it, even below 80%.",
                      isOn: bypass, disabled: !model.bypassAvailable && !isOn)

            if !isOn, let reason = model.bypassUnavailableReason {
                CGNoteBox(reason, symbol: "info.circle", tint: .secondary)
                    .padding(.leading, 34)
            }

            if isHolding {
                CGNoteBox("At \(limit)% macOS stops charging and the Mac runs on the adapter while the battery rests. ChargeGuard’s helper sets the Charge Limit in System Settings › Battery for you (below 80% too, where Settings itself won’t go) and puts your previous setting back when you turn Bypass off. When the battery is above the limit, macOS runs the Mac on battery until it is down there; from 80% to 50% that takes a few hours. macOS may also charge to 100% now and then to recalibrate the battery; your limit applies again afterwards. ChargeGuard never switches the Mac to battery power by itself while Bypass is on: sailing, automatic discharge, heat protection and the hardware percentage don’t apply. Your own Discharge, Pause and Calibration still work. It works with any charger; one too weak for what the Mac is doing is shown as “Weak adapter”.",
                          title: "How Bypass works", symbol: "powerplug.fill", tint: .green)
                    .padding(.leading, 34)
            }

            if isOn, let problem = macOS?.problem {
                CGNoteBox(problem, symbol: "exclamationmark.triangle.fill", tint: .orange)
                    .padding(.leading, 34)
            }
        }
    }
}
