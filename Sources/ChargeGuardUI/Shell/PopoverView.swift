import SwiftUI
import AppKit
import ChargeGuardShared

/// The menu bar popover: a compact control center for the charge limit and one-off actions.
/// Every optional row follows the `popover*` preferences.
public struct PopoverView: View {
    @Bindable var model: AppModel
    /// Slider value while dragging; nil when idle (the slider then mirrors the config).
    @State private var draftLimit: Double?

    public init(model: AppModel) { self.model = model }

    private var prefs: AppPreferences { model.prefs }
    private var battery: BatterySnapshot { model.battery }
    private var controlOn: Bool { model.config.controlEnabled }
    private var canAct: Bool { model.isHelperReady && controlOn }
    private var shownLimit: Int { draftLimit.map { Int($0.rounded()) } ?? model.config.chargeLimit }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ShellBanners(model: model)
            header
            if prefs.popoverShowSlider { limitSlider }
            if prefs.popoverShowPresets && !presets.isEmpty { presetChips }
            if prefs.popoverShowStatusLine { statusLine }
            if prefs.popoverShowBatteryDetails || prefs.popoverShowHealth || prefs.popoverShowAdapter {
                detailsCard
            }
            if prefs.popoverShowSailingHeatToggles { quickToggles }
            footer
        }
        .padding(16)
        .frame(width: 420)
        .background(prefs.reduceTransparency ? Color(nsColor: .windowBackgroundColor) : Color.clear)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 6) {
            PopoverLimitPill(value: shownLimit, isEditing: draftLimit != nil, isEnabled: controlOn)
                .fixedSize()
                .layoutPriority(1)
            Spacer(minLength: 2)
            if prefs.popoverShowDischargeButton {
                PopoverActionPill(title: "Discharge", activeTitle: "Discharging", symbol: "minus.circle.fill",
                                  tint: .orange, isActive: model.isDischargeActive,
                                  isEnabled: model.isDischargeActive || model.canStartDischarge,
                                  help: dischargeHelp, action: model.toggleDischarge)
            }
            if prefs.popoverShowTopUpButton {
                PopoverActionPill(title: "Top Up", activeTitle: "Topping Up", symbol: "plus.circle.fill",
                                  tint: .green, isActive: model.isTopUpActive,
                                  isEnabled: model.isTopUpActive || (canAct && !model.isCalibrationActive),
                                  help: topUpHelp, action: model.toggleTopUp)
            }
            PopoverIconButton(symbol: "square.grid.2x2", help: "Open ChargeGuard") {
                model.openMainWindow(.dashboard)
            }
        }
    }

    private var dischargeHelp: String {
        if model.isDischargeActive { return "Stop discharging and use the adapter again" }
        if let reason = model.dischargeUnavailableReason { return reason }
        return "Run from the battery down to \(model.dischargeTarget)% while plugged in"
    }

    private var topUpHelp: String {
        if model.isTopUpActive { return "Stop topping up and return to your limit" }
        if model.isCalibrationActive { return "Not available while calibration runs" }
        return "Charge to 100% once; your limit applies again after you unplug"
    }

    // MARK: Limit slider

    private var limitSlider: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "battery.25percent")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                Slider(value: sliderBinding,
                       in: Double(CGConstants.minimumChargeLimit)...Double(CGConstants.maximumChargeLimit),
                       onEditingChanged: sliderEditingChanged)
                    .controlSize(.small)
                    .accessibilityLabel("Charge limit")
                    .accessibilityValue("\(shownLimit) percent")
                Image(systemName: "battery.100percent")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Text(sliderCaption)
                .font(.system(size: 11))
                .foregroundStyle(draftLimit == nil ? Color.secondary : Color.accentColor)
                .monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .center)
        }
        .disabled(!controlOn)
    }

    private var sliderCaption: String {
        if draftLimit != nil { return "Release to set the limit to \(shownLimit)%" }
        if !controlOn { return "Charge control is off — macOS charges normally" }
        if !model.isHelperReady { return "Your limit takes effect once the helper is running" }
        let limit = model.config.chargeLimit
        if model.isCalibrationActive { return "Calibrating — your \(limit)% limit returns when it finishes" }
        if model.isTopUpActive {
            return limit >= 100 ? "Topping up to 100%" : "Top Up: charging to 100% — your \(limit)% limit returns after you unplug"
        }
        if model.isDischargeActive { return "Discharging to \(model.dischargeTarget)%, then holding there" }
        if model.isChargingPaused { return "Charging paused — your \(limit)% limit applies when it resumes" }
        if limit >= 100 { return "No limit — the battery charges to 100%" }
        if model.bypassInForce && model.macOSChargingToFull {
            return "macOS is recalibrating — your \(limit)% limit returns afterwards"
        }
        return "Charging stops at \(limit)%"
    }

    /// While dragging only the draft moves; the limit is committed on release. Keyboard
    /// adjustments (no drag session) commit immediately — the config push is debounced anyway.
    private var sliderBinding: Binding<Double> {
        Binding(
            get: { draftLimit ?? Double(model.config.chargeLimit) },
            set: { newValue in
                let rounded = newValue.rounded()
                if draftLimit != nil {
                    draftLimit = rounded
                } else if Int(rounded) != model.config.chargeLimit {
                    model.setChargeLimit(Int(rounded))
                }
            }
        )
    }

    private func sliderEditingChanged(_ editing: Bool) {
        if editing {
            draftLimit = Double(model.config.chargeLimit)
        } else {
            if let draft = draftLimit { model.setChargeLimit(Int(draft.rounded())) }
            draftLimit = nil
        }
    }

    // MARK: Presets

    private var presets: [Int] {
        Array(Set(prefs.limitPresets.map {
            min(max($0, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
        })).sorted().prefix(6).map { $0 }
    }

    private var presetChips: some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { value in
                PopoverPresetChip(value: value, isSelected: value == shownLimit, isEnabled: controlOn) {
                    model.setChargeLimit(value)
                }
            }
        }
    }

    // MARK: Status

    private var statusLine: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                ShellModeDot(color: CGTheme.color(for: model.mode))
                Text(model.statusMessage)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if model.helperStatus?.dryRun == true {
                    Text("TEST MODE")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Capsule().fill(Color.orange.opacity(0.15)))
                        .help("The helper runs in dry-run mode: decisions are logged but not applied")
                } else if let until = model.helperStatus?.state.pauseChargingUntil, until > Date() {
                    Button("Resume") { model.perform(.resumeCharging) }
                        .controlSize(.small)
                        .help("Paused until \(ShellFormat.time(until))")
                }
            }
            if let note = model.powerNote {
                Text(note.text)
                    .font(.system(size: 11))
                    .foregroundStyle(note.kind == .weakAdapter ? Color.orange : Color.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 16)
            }
        }
    }

    // MARK: Details

    private var detailsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if prefs.popoverShowBatteryDetails { metricsRow }
            if prefs.popoverShowHealth {
                if prefs.popoverShowBatteryDetails { Divider().opacity(0.6) }
                healthRow
            }
            if prefs.popoverShowAdapter {
                if prefs.popoverShowBatteryDetails || prefs.popoverShowHealth { Divider().opacity(0.6) }
                adapterRow
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }

    private var metricsRow: some View {
        HStack(alignment: .top, spacing: 6) {
            PopoverMetric(symbol: batterySymbol, value: "\(model.displayPercent)%",
                          caption: prefs.showHardwarePercentage ? "Hardware" : "Battery",
                          tint: CGTheme.color(for: model.mode))
            PopoverMetric(symbol: "clock", value: ShellFormat.remainingMinutes(model).map(ShellFormat.compactDuration) ?? "—",
                          caption: ShellFormat.timeCaption(model))
            PopoverMetric(symbol: battery.batteryPowerW >= 0 ? "arrow.down.to.line" : "arrow.up.to.line",
                          value: ShellFormat.signedWatts(battery.batteryPowerW),
                          caption: battery.batteryPowerW >= 0.05 ? "Charging" : (battery.batteryPowerW <= -0.05 ? "Draining" : "Idle"))
            if prefs.popoverShowTemperature {
                PopoverMetric(symbol: "thermometer.medium", value: ShellFormat.temperature(battery.temperatureC),
                              caption: "Temp", tint: battery.temperatureC >= model.config.maxTemperatureC ? .red : .secondary)
            }
            // The compact adapter figure only when the dedicated Power Adapter row is off.
            if !prefs.popoverShowAdapter && (battery.externalConnected || battery.adapterPhysicallyConnected) {
                PopoverMetric(symbol: "powerplug", value: battery.adapterPowerInW.map(ShellFormat.watts) ?? "—",
                              caption: "Adapter")
            }
        }
    }

    private var batterySymbol: String {
        switch model.displayPercent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private var healthRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "heart.text.square")
                .foregroundStyle(.pink)
                .font(.system(size: 13, weight: .semibold))
            Text("Health").font(.system(size: 12.5, weight: .semibold))
            Spacer()
            Text(healthSummary)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var healthSummary: String {
        var parts: [String] = []
        // Same format as the dashboard's Health tile (one decimal, not clamped: a new battery
        // can hold slightly more than its design capacity).
        if battery.healthPercent > 0 { parts.append(String(format: "%.1f%%", battery.healthPercent)) }
        if let condition = battery.healthCondition, !condition.isEmpty { parts.append(condition) }
        parts.append("\(battery.cycleCount) cycles")
        if battery.maxCapacitymAh > 0 { parts.append("\(battery.maxCapacitymAh) mAh") }
        return parts.joined(separator: " · ")
    }

    private var adapterRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "powerplug.fill")
                .foregroundStyle(battery.externalConnected ? Color.green : Color.secondary)
                .font(.system(size: 12, weight: .semibold))
            Text(adapterTitle)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(1)
            Spacer()
            Text(adapterDetail)
                .font(.system(size: 12))
                .lineLimit(1)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var adapterTitle: String {
        guard battery.externalConnected || battery.adapterPhysicallyConnected else { return "No adapter connected" }
        if let name = battery.adapter?.name, !name.isEmpty { return name }
        if let w = battery.adapter?.watts { return "\(w) W adapter" }
        return "Power adapter"
    }

    private var adapterDetail: String {
        guard let a = battery.adapter, battery.externalConnected || battery.adapterPhysicallyConnected else { return "" }
        var parts: [String] = []
        if let w = battery.adapterPowerInW, w.isFinite, w > 0 { parts.append("using " + ShellFormat.watts(w)) }
        if let v = a.voltageV { parts.append(String(format: "%.0f V", v)) }
        if let c = a.currentA { parts.append(String(format: "%.1f A", c)) }
        if parts.isEmpty, let w = a.watts { parts.append("\(w) W") }
        return parts.joined(separator: " · ")
    }

    // MARK: Quick toggles

    private var quickToggles: some View {
        VStack(spacing: 8) {
            quickToggle("Sailing Mode", symbol: "sailboat",
                        detail: "Resume charging only \(model.config.sailingRange)% below the limit",
                        isOn: Binding(get: { model.config.sailingMode },
                                      set: { v in model.updateConfig { $0.sailingMode = v } }))
            quickToggle("Heat Protection", symbol: "thermometer.sun",
                        detail: String(format: "Pause charging at %.0f °C or warmer", model.config.maxTemperatureC),
                        isOn: Binding(get: { model.config.heatProtection },
                                      set: { v in model.updateConfig { $0.heatProtection = v } }))
        }
        .disabled(!controlOn)
    }

    private func quickToggle(_ title: String, symbol: String, detail: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .labelsHidden()
        }
    }

    // MARK: Footer

    private var controlHelp: String {
        if !controlOn { return "macOS charges normally. Turn on to enforce your limit." }
        if !model.isHelperReady { return "Switched on, but not active until the helper is installed and running." }
        return "ChargeGuard manages charging. Turn off to let macOS charge normally."
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Divider().opacity(0.6)
            HStack(spacing: 8) {
                Toggle(isOn: Binding(get: { controlOn }, set: { model.setControlEnabled($0) })) {
                    HStack(spacing: 6) {
                        Image(systemName: "power")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(controlOn ? Color.green : Color.secondary)
                        Text("Charge Control").font(.system(size: 12.5, weight: .medium))
                    }
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(controlHelp)
                if controlOn && !model.isHelperReady {
                    Text("Not active")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.orange)
                        .help("Install the helper to enforce your limit")
                }
                Spacer()
                PopoverIconButton(symbol: "gearshape", help: "Settings", size: 24) {
                    model.openMainWindow(.settings)
                }
                PopoverIconButton(symbol: "rectangle.portrait.and.arrow.right", help: "Quit ChargeGuard (charging stays managed by the helper)", size: 24) {
                    // Embedded previews (e.g. the Popover settings page) must not quit the app.
                    if !model.isPreview { NSApp.terminate(nil) }
                }
            }
        }
    }
}
