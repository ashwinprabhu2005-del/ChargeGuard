import SwiftUI
import ChargeGuardShared

/// Appearance > Popover: choose what the menu-bar popover shows, edit the limit presets and
/// see the real `PopoverView` update live next to the settings.
public struct PopoverSettingsPage: View {
    @Bindable var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        PageScaffold {
            PBPageHeader(title: "Popover",
                         subtitle: "Choose what appears when you click ChargeGuard in the menu bar.",
                         symbol: SidebarPage.popover.symbol)

            PBAdaptiveColumns(breakpoint: 840, trailingWidth: 340) {
                settingsColumn
                VStack(alignment: .leading, spacing: 22) {
                    PopoverSettingsPreview(model: model)
                    SectionHeader("Limit Presets", symbol: "square.grid.3x1.below.line.grid.1x2")
                    PopoverSettingsPresetEditor(model: model)
                }
            }
        }
    }

    private var settingsColumn: some View {
        VStack(alignment: .leading, spacing: 22) {
            SectionHeader("Controls", symbol: "slider.horizontal.3")
            CGCard {
                ToggleRow("Charge Limit Slider", symbol: "slider.horizontal.below.rectangle",
                          subtitle: "Drag to change the limit; it is applied when you let go.",
                          isOn: $model.prefs.popoverShowSlider)
                PBDivider()
                ToggleRow("Limit Presets", symbol: "square.grid.3x1.below.line.grid.1x2",
                          subtitle: "One-click chips for your favorite limits.",
                          isOn: $model.prefs.popoverShowPresets)
                PBDivider()
                ToggleRow("Discharge Button", symbol: "minus.circle",
                          isOn: $model.prefs.popoverShowDischargeButton)
                PBDivider()
                ToggleRow("Top Up Button", symbol: "plus.circle",
                          isOn: $model.prefs.popoverShowTopUpButton)
            }

            SectionHeader("Information", symbol: "info.circle")
            CGCard {
                ToggleRow("Status Line", symbol: "text.bubble",
                          subtitle: "What ChargeGuard is doing right now.",
                          isOn: $model.prefs.popoverShowStatusLine)
                PBDivider()
                ToggleRow("Battery Details", symbol: "battery.75percent",
                          subtitle: "Percentage, time remaining and power.",
                          isOn: $model.prefs.popoverShowBatteryDetails)
                PBDivider()
                ToggleRow("Temperature", symbol: "thermometer.medium",
                          subtitle: "Battery temperature with a bar up to your heat limit.",
                          isOn: $model.prefs.popoverShowTemperature)
                PBDivider()
                ToggleRow("Apps Using Power", symbol: "cpu",
                          subtitle: "The busiest apps by CPU, GPU or both — switch in the popover.",
                          isOn: $model.prefs.popoverShowApps)
            }

            SectionHeader("Extras", symbol: "sparkles")
            CGCard {
                ToggleRow("Battery Health", symbol: "heart",
                          subtitle: "Capacity compared with new, and cycle count.",
                          isOn: $model.prefs.popoverShowHealth)
                PBDivider()
                ToggleRow("Power Adapter", symbol: "powerplug",
                          subtitle: "The adapter's name with live watts, amps and volts. When off, the battery details show a compact wattage instead.",
                          isOn: $model.prefs.popoverShowAdapter)
                PBDivider()
                ToggleRow("Sailing & Heat Toggles", symbol: "sailboat",
                          subtitle: "Quick switches for Sailing Mode and Heat Protection.",
                          isOn: $model.prefs.popoverShowSailingHeatToggles)
            }

            HStack {
                Spacer()
                Button("Restore Default Popover Layout") { restoreDefaults() }
                    .buttonStyle(PBSmallButtonStyle())
                    .disabled(isDefaultLayout)
            }
        }
    }

    // MARK: Defaults

    private var isDefaultLayout: Bool {
        let d = AppPreferences(), p = model.prefs
        return p.popoverShowSlider == d.popoverShowSlider
            && p.popoverShowDischargeButton == d.popoverShowDischargeButton
            && p.popoverShowTopUpButton == d.popoverShowTopUpButton
            && p.popoverShowStatusLine == d.popoverShowStatusLine
            && p.popoverShowBatteryDetails == d.popoverShowBatteryDetails
            && p.popoverShowHealth == d.popoverShowHealth
            && p.popoverShowTemperature == d.popoverShowTemperature
            && p.popoverShowAdapter == d.popoverShowAdapter
            && p.popoverShowApps == d.popoverShowApps
            && p.popoverAppColumns == d.popoverAppColumns
            && p.popoverShowPresets == d.popoverShowPresets
            && p.popoverShowSailingHeatToggles == d.popoverShowSailingHeatToggles
            && p.limitPresets == d.limitPresets
    }

    private func restoreDefaults() {
        let d = AppPreferences()
        var p = model.prefs
        p.popoverShowSlider = d.popoverShowSlider
        p.popoverShowDischargeButton = d.popoverShowDischargeButton
        p.popoverShowTopUpButton = d.popoverShowTopUpButton
        p.popoverShowStatusLine = d.popoverShowStatusLine
        p.popoverShowBatteryDetails = d.popoverShowBatteryDetails
        p.popoverShowHealth = d.popoverShowHealth
        p.popoverShowTemperature = d.popoverShowTemperature
        p.popoverShowAdapter = d.popoverShowAdapter
        p.popoverShowApps = d.popoverShowApps
        p.popoverAppColumns = d.popoverAppColumns
        p.popoverShowPresets = d.popoverShowPresets
        p.popoverShowSailingHeatToggles = d.popoverShowSailingHeatToggles
        p.limitPresets = d.limitPresets
        model.prefs = p   // one assignment → one save
    }
}

/// Live preview: the real popover, scaled down to fit the column, framed like a popover.
struct PopoverSettingsPreview: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SectionHeader("Live Preview", symbol: "eye")
            CGCard(padding: 16) {
                PBScaledToFit {
                    PopoverView(model: model)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(nsColor: .windowBackgroundColor))
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                        .padding(12)
                        // A picture of the popover, not a second set of live controls.
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                PBNote(text: "Updates instantly as you change the settings.", symbol: "sparkles")
            }
        }
        .onAppear { model.setPopoverPreviewVisible(true) }
        .onDisappear { model.setPopoverPreviewVisible(false) }
    }
}
