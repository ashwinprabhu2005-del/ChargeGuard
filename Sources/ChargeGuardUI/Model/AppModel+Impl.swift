import Foundation
import SwiftUI
import ChargeGuardShared
import BatteryKit
import SMCKit

// PLACEHOLDER IMPLEMENTATION — owned by the App Shell agent, who replaces/extends it.
extension AppModel {
    static let prefsKey = "prefs.v1"

    func loadPrefs() {
        if let data = UserDefaults.standard.data(forKey: Self.prefsKey),
           let p = try? JSONDecoder().decode(AppPreferences.self, from: data) {
            prefs = p
        }
    }

    func prefsDidChange(from old: AppPreferences) {
        guard !isPreview else { return }
        if let data = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(data, forKey: Self.prefsKey) }
        statusItemNeedsUpdate?()
    }

    func startImpl() {
        Task { await refreshImpl() }
    }

    func refreshImpl() async {
        battery = BatteryReader.snapshot()
        do {
            let s = try await HelperClient().sendAsync(.status)
            helperStatus = s.status
            if let c = s.status?.config { config = c }
            helperConnection = .connected
        } catch HelperClientError.notInstalled {
            helperStatus = nil
            helperConnection = .notInstalled
        } catch {
            helperConnection = .error(error.localizedDescription)
        }
        statusItemNeedsUpdate?()
    }

    func pushConfigDebounced() {
        let cfg = config
        Task {
            do { helperStatus = try await HelperClient().sendAsync(.set(cfg)).status }
            catch { lastError = error.localizedDescription }
        }
    }

    func performImpl(_ command: HelperCommand, value: Int?) {
        Task {
            do { helperStatus = try await HelperClient().sendAsync(.run(command, value: value)).status }
            catch { lastError = error.localizedDescription }
        }
    }

    func loadHistoryImpl(hours: Int) async {
        if let h = try? await HelperClient().sendAsync(.history(hours: hours)).history { history = h }
    }

    func refreshEnergyAppsImpl() async {
        energyApps = await EnergyMonitor.topEnergyApps(threshold: prefs.energyThreshold.value, limit: 10)
    }

    func installHelperImpl() async -> Bool { false }
    func uninstallHelperImpl() async -> Bool { false }
    func saveDebugFileImpl() {}
    func resetSettingsImpl() {}
}
