import SwiftUI
import ChargeGuardShared

/// Low Power Mode management, background refresh settings and the list of apps that
/// currently use significant energy.
public struct EnergyUsePage: View {
    @Bindable var model: AppModel
    public init(model: AppModel) { self.model = model }

    /// Refresh intervals offered for background dashboard updates (seconds).
    static let refreshIntervals: [Double] = [5, 10, 30, 60]

    public var body: some View {
        PageScaffold {
            CGPageHeader("Energy Use",
                         subtitle: "Stretch your battery with Low Power Mode and spot apps that drain it.",
                         symbol: SidebarPage.energyUse.symbol)
            HelperRequiredBanner(model: model)

            CGSection("Low Power Mode", symbol: "leaf",
                      help: "Low Power Mode lowers performance and background activity to save energy. ChargeGuard can switch it for you depending on the power source and battery level.") {
                EnergyLowPowerCard(model: model)
                    .disabled(!model.isHelperReady)
            }

            CGSection("Dashboard Updates", symbol: "arrow.triangle.2.circlepath") {
                CGCard {
                    ToggleRow("Background Dashboard Updates", symbol: "menubar.arrow.up.rectangle",
                              subtitle: "Keep the menu bar current while no ChargeGuard window is open. Turn off to save energy; the menu bar then updates about once a minute, and live while the popover or this window is open.",
                              isOn: $model.prefs.backgroundUpdates)
                    CGRowDivider(inset: 34)
                    SettingRow("Refresh every", symbol: "timer") {
                        Picker("Refresh every", selection: $model.prefs.refreshIntervalSeconds) {
                            ForEach(intervalOptions, id: \.self) { s in
                                Text("\(Int(s)) s").tag(s)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    .disabled(!model.prefs.backgroundUpdates)
                    .opacity(model.prefs.backgroundUpdates ? 1 : 0.5)
                    .help(model.prefs.backgroundUpdates ? "" : "Turn on Background Dashboard Updates to choose an interval.")
                }
            }

            CGSection("Apps Using Significant Energy", symbol: "bolt.horizontal.circle") {
                EnergyAppsCard(model: model)
            }
        }
    }

    /// Standard intervals, plus the current value if it was set to something else
    /// (so the picker never shows an empty selection).
    private var intervalOptions: [Double] {
        let current = model.prefs.refreshIntervalSeconds
        return Self.refreshIntervals.contains(current) ? Self.refreshIntervals
            : (Self.refreshIntervals + [current]).sorted()
    }
}

/// Low Power Mode policy picker, threshold and the current state.
struct EnergyLowPowerCard: View {
    @Bindable var model: AppModel

    private var policy: LowPowerModePolicy { model.config.lowPowerMode }
    private var isOn: Bool { model.helperStatus?.lowPowerModeEnabled ?? model.battery.lowPowerModeEnabled }

    private var threshold: Binding<Int> {
        Binding(get: { model.config.lowPowerThreshold },
                set: { v in model.updateConfig { $0.lowPowerThreshold = v } })
    }

    private var policyExplanation: String {
        switch policy {
        case .unmanaged: return "ChargeGuard leaves Low Power Mode alone; set it in System Settings › Battery."
        case .alwaysOff: return "Low Power Mode is kept off."
        case .alwaysOn: return "Low Power Mode is kept on, plugged in or not."
        case .onBatteryOnly: return "On while running on battery, off when plugged in."
        case .onBatteryBelowThreshold:
            return "Turns on when running on battery at or below \(model.config.lowPowerThreshold)%, off when plugged in."
        }
    }

    var body: some View {
        CGCard {
            SettingRow("Low Power Mode", symbol: "leaf", subtitle: policyExplanation) {
                Picker("Low Power Mode", selection: model.chargeConfigBinding(\.lowPowerMode)) {
                    ForEach(LowPowerModePolicy.allCases) { p in Text(p.title).tag(p) }
                }
                .labelsHidden()
                .fixedSize()
            }

            if policy == .onBatteryBelowThreshold {
                CGRowDivider(inset: 34)
                SettingRow("Turn on at or below", symbol: "battery.25percent") {
                    HStack(spacing: 8) {
                        Text("\(model.config.lowPowerThreshold)%")
                            .monospacedDigit()
                            .frame(minWidth: 40, alignment: .trailing)
                        Stepper("Threshold", value: threshold, in: 5...95, step: 5)
                            .labelsHidden()
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }

            CGRowDivider(inset: 34)

            HStack(spacing: 10) {
                Image(systemName: isOn ? "leaf.fill" : "leaf")
                    .foregroundStyle(isOn ? Color.green : Color.secondary)
                    .frame(width: 24)
                Text("Right now").font(.callout).foregroundStyle(.secondary)
                Spacer()
                HStack(spacing: 6) {
                    CGStatusDot(isOn ? .green : .secondary)
                    Text(isOn ? "Low Power Mode is on" : "Low Power Mode is off")
                        .font(.callout.weight(.medium))
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: policy)
    }
}
