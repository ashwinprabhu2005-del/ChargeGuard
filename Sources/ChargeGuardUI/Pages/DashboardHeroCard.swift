import SwiftUI
import ChargeGuardShared

/// Top card of the dashboard: the battery gauge, current mode and status message, the
/// key facts (limit, power source, time), the two quick actions and — when the window
/// is wide enough — a quick charge-limit control.
struct DashboardHeroCard: View {
    @Bindable var model: AppModel

    private var battery: BatterySnapshot { model.battery }
    private var state: ControllerState? { model.helperStatus?.state }
    private var mode: ControlMode { model.mode }
    private var tint: Color { DashboardPalette.gaugeTint(mode: mode, percent: model.displayPercent) }

    /// Limit shown on the ring: only while charge control is actually enforcing one.
    private var activeLimit: Int? {
        guard model.isHelperReady, model.config.controlEnabled, model.config.hasLimit else { return nil }
        return model.config.chargeLimit
    }

    private var gaugeCaption: String? {
        guard battery.hasBattery else { return "No battery" }
        if model.prefs.showHardwarePercentage { return "macOS shows \(battery.percent)%" }
        return String(format: "Hardware %.1f%%", battery.hardwarePercent)
    }

    var body: some View {
        CGCard(padding: 24) {
            // Widest layout first; ViewThatFits falls back as the window narrows.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 32) {
                    gauge(diameter: 188)
                    // A bounded ideal width lets long status lines wrap here instead of
                    // making ViewThatFits drop the limit panel.
                    details.frame(minWidth: 240, idealWidth: 300, maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 16)
                    DashboardLimitPanel(model: model)
                        .frame(width: 236)
                }
                HStack(alignment: .center, spacing: 28) {
                    gauge(diameter: 188)
                    details
                    Spacer(minLength: 0)
                }
                HStack(alignment: .center, spacing: 20) {
                    gauge(diameter: 148)
                    details
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func gauge(diameter: CGFloat) -> some View {
        DashboardBatteryGauge(percent: model.displayPercent, limit: activeLimit, tint: tint,
                              symbol: CGTheme.symbol(for: mode), caption: gaugeCaption,
                              diameter: diameter, lineWidth: diameter > 160 ? 16 : 13)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                CGModeChip(mode: mode)
                Text(model.statusMessage.isEmpty ? mode.title : model.statusMessage)
                    .font(.title2.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
            }
            VStack(alignment: .leading, spacing: 7) {
                limitFact
                powerSourceFact
                if let note = model.powerNote {
                    DashboardHeroFact(symbol: note.kind == .weakAdapter ? "exclamationmark.triangle" : "info.circle",
                                      text: note.text, secondary: note.kind == .macOSBolt)
                }
                if let time = timeFact { DashboardHeroFact(symbol: "clock", text: time) }
            }
            quickActions
        }
        .animation(.smooth, value: mode)
    }

    @ViewBuilder private var limitFact: some View {
        // Without the helper the status message already says the limit is inactive.
        if model.isHelperReady {
            if !model.config.controlEnabled {
                DashboardHeroFact(symbol: "power", text: "Charge control is off — macOS manages charging", secondary: true)
            } else if model.config.hasLimit {
                DashboardHeroFact(symbol: "target", text: "Charge limit \(model.config.chargeLimit)%"
                                  + (model.config.sailingMode ? " · resumes at \(model.config.sailingLowerBound)%" : ""))
            } else {
                DashboardHeroFact(symbol: "target", text: "No charge limit (100%)")
            }
        }
    }

    @ViewBuilder private var powerSourceFact: some View {
        if battery.adapterPhysicallyConnected || battery.externalConnected {
            let name = battery.adapter?.name ?? battery.adapter?.watts.map { "\($0) W adapter" } ?? "power adapter"
            let suffix = model.helperStatus?.adapterEnabled == false ? " (input paused)" : ""
            DashboardHeroFact(symbol: "powerplug.fill", text: "Connected to \(name)\(suffix)")
        } else if battery.hasBattery {
            DashboardHeroFact(symbol: "bolt.slash", text: "Running on battery")
        }
    }

    private var timeFact: String? {
        guard let estimate = model.timeEstimate else { return nil }
        return "\(DashboardFormat.duration(minutes: estimate.minutes)) \(estimate.phrase)"
    }

    private var quickActions: some View {
        let topUp = state?.topUpActive ?? false
        let discharging = state?.dischargeActive ?? false
        let controlUsable = model.isHelperReady && model.config.controlEnabled
        let topUpButton = PillButton(topUp ? "Stop Top Up" : "Top Up", symbol: "plus.circle", isActive: topUp) {
            model.perform(topUp ? .stopTopUp : .startTopUp)
        }
        .disabled(!topUp && (!controlUsable || model.isCalibrationActive))
        .help(model.isCalibrationActive && !topUp ? "Not available while calibration runs."
                                                  : "Charge to 100% once. Ends when you unplug.")

        let dischargeButton = PillButton(discharging ? "Stop Discharge" : "Discharge", symbol: "minus.circle",
                                         isActive: discharging) {
            model.perform(discharging ? .stopDischarge : .startDischarge)
        }
        .disabled(!discharging && !model.canStartDischarge)
        .help(model.dischargeUnavailableReason.map { $0 + "." }
              ?? "Run from the battery while plugged in, down to the charge limit.")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { topUpButton; dischargeButton }
            VStack(alignment: .leading, spacing: 8) { topUpButton; dischargeButton }
        }
        .padding(.top, 2)
    }
}

/// One icon + text line in the hero card.
struct DashboardHeroFact: View {
    let symbol: String
    let text: String
    var secondary: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(text)
                .font(.callout)
                .foregroundStyle(secondary ? .secondary : .primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Compact charge-limit control shown at the right of the hero card on wide windows.
struct DashboardLimitPanel: View {
    @Bindable var model: AppModel
    /// Slider value while dragging; the limit is only sent on release.
    @State private var draftLimit: Double?

    private var enabled: Bool { model.isHelperReady && model.config.controlEnabled }
    private var shownLimit: Int { draftLimit.map { Int($0.rounded()) } ?? model.config.chargeLimit }

    private var limitBinding: Binding<Double> {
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

    private var caption: String {
        if draftLimit != nil { return "Release to set the limit to \(shownLimit)%." }
        if !model.isHelperReady { return "Install the helper to enforce a limit." }
        if !model.config.controlEnabled { return "Charge control is off." }
        if model.bypassInForce {
            if model.macOSChargingToFull { return "macOS is recalibrating the battery; this limit returns afterwards." }
            switch model.mode {
            case .lowering: return "Bypass: macOS is bringing the battery down to this limit."
            case .weakAdapter: return "Bypass: macOS stops charging here. This charger can't power the Mac right now."
            default: return "Bypass: macOS holds the battery here, the Mac runs on the adapter."
            }
        }
        var parts: [String] = []
        if model.config.sailingMode && model.config.hasLimit { parts.append("Sailing to \(model.config.sailingLowerBound)%") }
        if model.config.automaticDischarge { parts.append("auto-discharge on") }
        if model.config.heatProtection { parts.append("heat guard \(Int(model.config.maxTemperatureC)) °C") }
        if parts.isEmpty { return model.config.hasLimit ? "Charging stops here." : "Charges to full." }
        let text = parts.joined(separator: " · ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Charge Limit").font(.callout).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline) {
                Text("\(shownLimit)%")
                    .font(.system(size: 30, weight: .semibold))
                    .contentTransition(.numericText(value: Double(shownLimit)))
                Spacer(minLength: 4)
                Stepper("Charge limit", value: Binding(get: { model.config.chargeLimit },
                                                       set: { model.setChargeLimit($0) }),
                        in: CGConstants.minimumChargeLimit...CGConstants.maximumChargeLimit)
                    .labelsHidden()
            }
            // No `step:` — on macOS that draws a tick mark per step (81 here). The binding
            // rounds to whole percents instead.
            Slider(value: limitBinding,
                   in: Double(CGConstants.minimumChargeLimit)...Double(CGConstants.maximumChargeLimit),
                   onEditingChanged: sliderEditingChanged)
                .controlSize(.small)
                .accessibilityLabel("Charge limit")
                .accessibilityValue("\(shownLimit) percent")
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.045)))
        .disabled(!enabled)
        .animation(.smooth(duration: 0.2), value: model.config.chargeLimit)
    }
}
