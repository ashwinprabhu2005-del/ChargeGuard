import SwiftUI
import ChargeGuardShared

/// Settings (gear button): quick actions, helper status/maintenance, conflict warning,
/// license and about.
public struct SettingsPage: View {
    @Bindable var model: AppModel
    @State private var confirmReset = false
    @State private var confirmRemoveHelper = false

    public init(model: AppModel) { self.model = model }

    /// Removing makes sense whenever any installed piece exists — even if the helper isn't
    /// running (a leftover binary, LaunchDaemon plist or command-line tool).
    private var canRemoveHelper: Bool {
        guard !model.helperOperationInProgress else { return false }
        if model.isPreview { return model.helperConnection != .notInstalled }
        return model.helperConnection != .notInstalled || model.helperArtifactsInstalled
    }

    public var body: some View {
        PageScaffold {
            PBPageHeader(title: "Settings",
                         subtitle: "Maintenance, the background helper and information about ChargeGuard.",
                         symbol: SidebarPage.settings.symbol)

            if model.conflictingToolDetected {
                SettingsConflictCard(model: model)
            }

            SectionHeader("Quick Action", symbol: "bolt")
            quickActions

            SectionHeader("Helper", symbol: "lock.shield",
                          help: "The helper is a small background service with administrator rights. It is the only part of ChargeGuard that can change charging, and it restores macOS defaults when removed.")
            SettingsHelperCard(model: model)

            SectionHeader("License", symbol: "checkmark.seal")
            SettingsLicenseCard()

            SectionHeader("About", symbol: "info.circle")
            SettingsAboutCard(model: model)

            Text("ChargeGuard \(CGConstants.appVersion) — free & open")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
    }

    // MARK: Quick actions

    private var quickActions: some View {
        CGCard {
            Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                GridRow {
                    WideButton("Show Onboarding") { model.showOnboarding = true }
                        .help("Walk through the welcome and setup steps again.")
                    WideButton("Save Debug File") { model.saveDebugFile() }
                        .help("Save a report with settings, helper status and recent log lines — useful when asking for help.")
                }
                GridRow {
                    WideButton("Reset Settings") { confirmReset = true }
                        .help("Restore all ChargeGuard settings to their defaults.")
                        .alert("Reset all settings?", isPresented: $confirmReset) {
                            Button("Reset", role: .destructive) { model.resetSettings() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("The charge limit goes back to 80%, schedules are removed, and every option — including the menu bar and popover layout — returns to its default.")
                        }
                    WideButton("Remove Helper", role: .destructive) { confirmRemoveHelper = true }
                        .disabled(!canRemoveHelper)
                        .opacity(canRemoveHelper ? 1 : 0.45)
                        .help("Uninstall the background helper and return charging to macOS.")
                        .alert("Remove the helper?", isPresented: $confirmRemoveHelper) {
                            Button("Remove Helper", role: .destructive) {
                                Task { await model.uninstallHelper(purgeData: false) }
                            }
                            Button("Remove Helper & Data", role: .destructive) {
                                Task { await model.uninstallHelper(purgeData: true) }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("This restores macOS default charging: the battery charges to 100% again, the power adapter is always used and the MagSafe LED goes back to normal. Charge limits, discharge and schedules stop working until you install the helper again.\n\n“Remove Helper & Data” also deletes settings, history and logs — after checking that charging is back to normal, so the log is kept if it isn’t. You’ll be asked for an administrator password.")
                        }
                }
            }
        }
    }
}
