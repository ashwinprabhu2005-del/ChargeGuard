import Foundation
import AppKit
import ChargeGuardShared

// Preference persistence and the system-level side effects of individual preferences
// (Dock icon, appearance, login item, notification permission, refresh rate).
extension AppModel {
    static let prefsKey = "prefs.v1"

    func loadPrefs() {
        guard let data = UserDefaults.standard.data(forKey: Self.prefsKey),
              let stored = try? JSONDecoder().decode(AppPreferences.self, from: data) else { return }
        let rt = runtime
        rt.loadingPrefs = true
        prefs = stored
        rt.loadingPrefs = false
    }

    func prefsDidChange(from old: AppPreferences) {
        if prefs.popoverAppColumns != old.popoverAppColumns || prefs.popoverShowApps != old.popoverShowApps {
            restartLiveSampling()
        }
        guard !isPreview else { return }
        let rt = runtime
        guard !rt.loadingPrefs else { return }
        if let data = try? JSONEncoder().encode(prefs) {
            UserDefaults.standard.set(data, forKey: Self.prefsKey)
        }
        statusItemNeedsUpdate?()
        guard rt.started, !rt.suppressPrefSideEffects else { return }

        if prefs.showDockIcon != old.showDockIcon { applyDockIconPreference() }
        if prefs.appearance != old.appearance { applyAppearancePreference() }
        if prefs.launchAtLogin != old.launchAtLogin { applyLaunchAtLoginPreference() }
        if prefs.anyNotificationEnabled && prefs.enabledNotificationFlags != old.enabledNotificationFlags
            && prefs.onboardingCompleted {
            NotificationManager.shared.requestAuthorizationIfNeeded { [weak self] in
                self?.refreshNotificationAuthorization()
            }
        }
        if prefs.backgroundUpdates != old.backgroundUpdates || prefs.refreshIntervalSeconds != old.refreshIntervalSeconds {
            reschedulePolling()
        }
        if prefs.energyThreshold != old.energyThreshold, !energyApps.isEmpty {
            Task { await refreshEnergyAppsImpl() }
        }
    }

    /// Applies every side effect once at launch (prefs were loaded before `start()`).
    func applyAllPreferenceSideEffects() {
        applyDockIconPreference()
        applyAppearancePreference()
        syncLaunchAtLoginPreference()
    }

    // MARK: Dock icon

    func applyDockIconPreference() {
        let policy: NSApplication.ActivationPolicy = prefs.showDockIcon ? .regular : .accessory
        guard NSApp.activationPolicy() != policy else { return }
        let visibleWindows = NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) && $0.canBecomeMain }
        NSApp.setActivationPolicy(policy)
        // Switching to .accessory deactivates the app and drops open windows behind others;
        // bring them back so toggling the Dock icon from the window does not "lose" it.
        if !visibleWindows.isEmpty {
            DispatchQueue.main.async {
                NSApp.activate()
                visibleWindows.forEach { $0.makeKeyAndOrderFront(nil) }
            }
        }
    }

    // MARK: Appearance

    func applyAppearancePreference() {
        switch prefs.appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Launch at login

    private func applyLaunchAtLoginPreference() {
        let wanted = prefs.launchAtLogin
        do {
            try LaunchAtLogin.setEnabled(wanted)
        } catch {
            reportError("Couldn't \(wanted ? "enable" : "disable") Launch at Login: \(error.localizedDescription)")
            setPrefWithoutSideEffects { $0.launchAtLogin = LaunchAtLogin.isEnabled }
        }
    }

    /// The user can remove the login item in System Settings; reflect the real state.
    private func syncLaunchAtLoginPreference() {
        let actual = LaunchAtLogin.isEnabled
        if prefs.launchAtLogin != actual, !LaunchAtLogin.requiresApproval {
            setPrefWithoutSideEffects { $0.launchAtLogin = actual }
        }
    }

    func setPrefWithoutSideEffects(_ mutate: (inout AppPreferences) -> Void) {
        let rt = runtime
        rt.suppressPrefSideEffects = true
        mutate(&prefs)
        rt.suppressPrefSideEffects = false
    }
}

extension AppPreferences {
    /// Notification toggles in a fixed order (used to detect "a toggle was switched on").
    var enabledNotificationFlags: [Bool] {
        [notifyLimitReached, notifyHeatProtection, notifyCalibration, notifyTopUpFinished,
         notifyDischargeFinished, notifyHelperProblems]
    }

    var anyNotificationEnabled: Bool { enabledNotificationFlags.contains(true) }
}
