import AppKit
import SwiftUI
import ChargeGuardShared

/// Appearance > Other: display options, appearance mode, MagSafe LED and notifications.
public struct OtherPage: View {
    @Bindable var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        PageScaffold {
            PBPageHeader(title: "Other",
                         subtitle: "Display, appearance, MagSafe LED and notifications.",
                         symbol: SidebarPage.other.symbol)

            SectionHeader("Display", symbol: "display")
            CGCard {
                ToggleRow("Show Hardware Percentage", symbol: "percent",
                          subtitle: percentComparison + ". Applies to the menu bar, popover and dashboard.",
                          help: "macOS shows a smoothed percentage that reaches 100% slightly before the battery is completely full and holds it there for a while. The hardware percentage is the battery’s own raw reading (current charge ÷ full-charge capacity), so it is often a few points lower near the top. This option only changes what ChargeGuard displays — whether the charge limit is decided by the hardware value is set in Charge Control › Decide Using Hardware Percentage.",
                          isOn: $model.prefs.showHardwarePercentage)
                PBDivider()
                ToggleRow("Show Dock Icon", symbol: "dock.rectangle",
                          subtitle: "When off, ChargeGuard lives only in the menu bar.",
                          isOn: $model.prefs.showDockIcon)
                PBDivider()
                ToggleRow("Reduce Transparency", symbol: "drop.halffull",
                          subtitle: "Use solid backgrounds instead of translucent materials.",
                          isOn: $model.prefs.reduceTransparency)
                PBDivider()
                appearanceRow
            }

            SectionHeader("MagSafe LED", symbol: "lightbulb.led",
                          help: "Newer MacBooks have a small light in the MagSafe connector. ChargeGuard can set it to reflect the charge limit, or switch it off.")
            OtherMagSafeLEDCard(model: model)

            SectionHeader("Notifications", symbol: "bell.badge")
            OtherNotificationsCard(model: model)
        }
    }

    /// Like `SettingRow`, but with the title and subtitle stacked beside the swatches so
    /// the taller control does not push the subtitle down.
    private var appearanceRow: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "circle.lefthalf.filled").font(.body).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text("Appearance Mode").font(.body.weight(.semibold))
                Text("Follow macOS, or always use a light or dark look.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            OtherAppearancePicker(selection: $model.prefs.appearance)
                .padding(.top, 6)
        }
    }

    /// "macOS shows 80% · hardware reads 77.4%" — makes the difference concrete.
    private var percentComparison: String {
        let battery = model.battery
        guard battery.hasBattery else { return "Show the battery’s raw reading instead of the macOS percentage." }
        let hardware = battery.hardwarePercent.formatted(.number.precision(.fractionLength(1)))
        return "macOS shows \(battery.percent)% · hardware reads \(hardware)%"
    }
}

/// Toggles for every notification preference.
struct OtherNotificationsCard: View {
    @Bindable var model: AppModel

    /// macOS will not show ChargeGuard's notifications.
    private var blocked: Bool {
        model.notificationAuthorization == .denied || model.notificationAuthorization == .unavailable
    }

    private var blockedText: String {
        model.notificationAuthorization == .unavailable
            ? "Notifications only work when ChargeGuard runs as an app (ChargeGuard.app)."
            : "Notifications are turned off for ChargeGuard in System Settings, so these switches have no effect until you allow them there."
    }

    var body: some View {
        CGCard {
            if blocked {
                HStack(alignment: .top) {
                    PBNote(text: blockedText, symbol: "bell.slash.fill", tint: .orange)
                    Spacer(minLength: 0)
                }
                PBDivider()
            }
            Group { toggles }
                .opacity(blocked ? 0.5 : 1)
            HStack {
                PBNote(text: "Banners and sounds are managed in System Settings.", symbol: "bell")
                Spacer(minLength: 8)
                Button {
                    openNotificationSettings()
                } label: {
                    Label("Notification Settings", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(PBSmallButtonStyle())
            }
            .padding(.top, 2)
        }
        .onAppear { model.refreshNotificationAuthorization() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshNotificationAuthorization()
        }
    }

    @ViewBuilder private var toggles: some View {
            ToggleRow("Charge Limit Reached", symbol: "flag.checkered",
                      isOn: $model.prefs.notifyLimitReached)
            PBDivider()
            ToggleRow("Top Up Finished", symbol: "bolt.fill",
                      isOn: $model.prefs.notifyTopUpFinished)
            PBDivider()
            ToggleRow("Discharge Finished", symbol: "battery.25percent",
                      isOn: $model.prefs.notifyDischargeFinished)
            PBDivider()
            ToggleRow("Heat Protection", symbol: "thermometer.high",
                      subtitle: "When charging pauses because the battery is warm, and when it resumes.",
                      isOn: $model.prefs.notifyHeatProtection)
            PBDivider()
            ToggleRow("Calibration Progress", symbol: "slider.horizontal.3",
                      subtitle: "Each calibration step and the end of the routine.",
                      isOn: $model.prefs.notifyCalibration)
            PBDivider()
            ToggleRow("Helper Problems", symbol: "exclamationmark.triangle",
                      subtitle: "If the background helper stops responding.",
                      isOn: $model.prefs.notifyHelperProblems)
    }

    /// Opens the Notifications pane of System Settings, focused on ChargeGuard when
    /// macOS supports the `id` parameter (it is ignored otherwise).
    private func openNotificationSettings() {
        let base = "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
        let target = URL(string: base + "?id=" + CGConstants.appBundleID) ?? URL(string: base)
        if let target { NSWorkspace.shared.open(target) }
    }
}
