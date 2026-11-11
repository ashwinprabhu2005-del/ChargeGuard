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
        if battery.isCharging, let m = battery.timeToFullMinutes, m > 0 {
            return "\(DashboardFormat.duration(minutes: m)) until full"
        }
        if !battery.externalConnected, let m = battery.timeToEmptyMinutes, m > 0 {
            return "\(DashboardFormat.duration(minutes: m)) remaining"
        }
        return nil
    }

    private var quickActions: some View {
        let topUp = state?.topUpActive ?? false
        let discharging = state?.dischargeActive ?? false
        let controlUsable = model.isHelperReady && model.config.controlEnabled
        let topUpButton = PillButton(topUp ? "Stop Top Up" : "Top Up", symbol: "plus.circle", isActive: topUp) {
            model.perform(topUp ? .stopTopUp : .startTopUp)
        }
        .disabled(!controlUsable)
        .help("Charge to 100% once. Ends when you unplug.")

        let dischargeButton = PillButton(discharging ? "Stop Discharge" : "Discharge", symbol: "minus.circle",
                                         isActive: discharging) {
            model.perform(discharging ? .stopDischarge : .startDischarge)
        }
        .disabled(!controlUsable || !model.capabilities.supportsDischarge)
        .help(model.capabilities.supportsDischarge
              ? "Run from the battery while plugged in, down to the charge limit."
              : "Forced discharge is not supported on this Mac.")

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

    private var enabled: Bool { model.isHelperReady && model.config.controlEnabled }

    private var limitBinding: Binding<Double> {
        Binding(get: { Double(model.config.chargeLimit) },
                set: { model.setChargeLimit(Int($0.rounded())) })
    }

    private var caption: String {
        if !model.isHelperReady { return "Install the helper to enforce a limit." }
        if !model.config.controlEnabled { return "Charge control is off." }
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
                Text("\(model.config.chargeLimit)%")
                    .font(.system(size: 30, weight: .semibold))
                    .contentTransition(.numericText(value: Double(model.config.chargeLimit)))
                Spacer(minLength: 4)
                Stepper("Charge limit", value: Binding(get: { model.config.chargeLimit },
                                                       set: { model.setChargeLimit($0) }),
                        in: CGConstants.minimumChargeLimit...CGConstants.maximumChargeLimit)
                    .labelsHidden()
            }
            // No `step:` — on macOS that draws a tick mark per step (81 here). The binding
            // rounds to whole percents instead.
            Slider(value: limitBinding,
                   in: Double(CGConstants.minimumChargeLimit)...Double(CGConstants.maximumChargeLimit))
                .controlSize(.small)
                .accessibilityLabel("Charge limit")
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
