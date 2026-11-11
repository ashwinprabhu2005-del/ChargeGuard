import Foundation
import ChargeGuardShared

// Config synchronisation and commands.
//
// The UI edits `config` locally (instant feedback) and the change is pushed to the helper
// after a 300 ms pause. Pushes are serialised: while one is in flight, further edits only
// mark "push again", and the latest config is sent when the first reply arrives. Edits made
// while the helper is unreachable are kept in UserDefaults ("unsynced") and pushed as soon
// as it becomes reachable (e.g. right after installing it from onboarding).
extension AppModel {
    static let unsyncedConfigKey = "config.unsynced.v1"
    static let configPushDelay: UInt64 = 300_000_000 // ns

    // MARK: Debounced push

    func pushConfigDebounced() {
        let rt = runtime
        rt.configGeneration &+= 1
        rt.configPushTask?.cancel()
        rt.configPushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: AppModel.configPushDelay)
            guard !Task.isCancelled, let self else { return }
            self.runtime.configPushTask = nil
            await self.flushConfigPush()
        }
    }

    /// Sends the current local config now (cancelling a pending debounce).
    func flushConfigPush() async {
        let rt = runtime
        rt.configPushTask?.cancel()
        rt.configPushTask = nil
        if rt.configPushInFlight {
            rt.configPushAgain = true
            return
        }
        rt.configPushInFlight = true
        defer { rt.configPushInFlight = false }
        while true {
            rt.configPushAgain = false
            let generation = rt.configGeneration
            let snapshot = config
            do {
                let response = try await helperClient.sendAsync(.set(snapshot))
                clearUnsyncedConfig()
                // Newer edits arrived while this one travelled: send those before adopting.
                if rt.configPushAgain { continue }
                rt.configPushInFlight = false
                if let status = response.status { applyHelperStatus(status, requestGeneration: generation) }
                return
            } catch HelperClientError.notInstalled {
                saveUnsyncedConfig(snapshot)
                return
            } catch HelperClientError.helperError(let message) {
                reportError("The helper rejected the new settings: \(message)")
                return
            } catch {
                // Keep the edit so it is retried once the helper is reachable again.
                saveUnsyncedConfig(snapshot)
                reportError("Couldn't save settings to the helper: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                return
            }
        }
    }

    // MARK: Unsynced config persistence

    func saveUnsyncedConfig(_ config: ChargeConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        UserDefaults.standard.set(data, forKey: Self.unsyncedConfigKey)
    }

    func loadUnsyncedConfig() -> ChargeConfig? {
        guard let data = UserDefaults.standard.data(forKey: Self.unsyncedConfigKey) else { return nil }
        return (try? JSONDecoder().decode(ChargeConfig.self, from: data))?.validated()
    }

    func clearUnsyncedConfig() {
        UserDefaults.standard.removeObject(forKey: Self.unsyncedConfigKey)
    }

    /// At launch, show the user's last local choices until the helper answers.
    func restoreUnsyncedConfig() {
        if let pending = loadUnsyncedConfig(), pending != config { config = pending }
    }

    // MARK: Commands

    func performImpl(_ command: HelperCommand, value: Int?) {
        let rt = runtime
        rt.recentUserCommands[command] = Date()

        // Commands that change the config are mirrored locally right away so the UI responds
        // instantly; bumping the generation stops older in-flight replies from undoing it.
        let mirrorsConfig = applyCommandLocally(command, value: value)
        if mirrorsConfig { rt.configGeneration &+= 1 }

        Task { [weak self] in
            guard let self else { return }
            // Preserve ordering: a pending config edit must reach the helper first.
            if self.runtime.configPushTask != nil { await self.flushConfigPush() }
            let generation = self.runtime.configGeneration
            do {
                let response = try await self.helperClient.sendAsync(.run(command, value: value))
                if let status = response.status {
                    self.applyHelperStatus(status, requestGeneration: generation)
                }
            } catch HelperClientError.notInstalled {
                if mirrorsConfig {
                    self.saveUnsyncedConfig(self.config)
                } else {
                    self.reportError("Install the ChargeGuard helper to use “\(Self.title(for: command))”.")
                }
            } catch HelperClientError.helperError(let message) {
                self.reportError(message)
            } catch {
                self.reportError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            await self.refreshImpl()
        }
    }

    /// Mirrors config-changing commands into the local config. Returns true when it did.
    @discardableResult
    private func applyCommandLocally(_ command: HelperCommand, value: Int?) -> Bool {
        var c = config
        switch command {
        case .setLimit:
            guard let value else { return false }
            c.chargeLimit = value
        case .enableControl:
            c.controlEnabled = true
        case .disableControl:
            c.controlEnabled = false
        default:
            return false
        }
        c = c.validated()
        if c != config { config = c }
        return true
    }

    static func title(for command: HelperCommand) -> String {
        switch command {
        case .startTopUp: return "Top Up"
        case .stopTopUp: return "Stop Top Up"
        case .startDischarge: return "Discharge"
        case .stopDischarge: return "Stop Discharge"
        case .startCalibration: return "Calibration"
        case .cancelCalibration: return "Cancel Calibration"
        case .enableControl: return "Enable Charge Control"
        case .disableControl: return "Disable Charge Control"
        case .setLimit: return "Set Charge Limit"
        case .pauseCharging: return "Pause Charging"
        case .resumeCharging: return "Resume Charging"
        case .reapply: return "Re-apply"
        }
    }

    // MARK: Convenience used by the shell (popover, menu, URL scheme)

    var isTopUpActive: Bool { helperStatus?.state.topUpActive ?? false }
    var isDischargeActive: Bool { helperStatus?.state.dischargeActive ?? false }

    var isChargingPaused: Bool {
        if let until = helperStatus?.state.pauseChargingUntil { return until > Date() }
        return mode == .paused
    }

    /// Discharge stops at the limit, never below the safety floor.
    var dischargeTarget: Int { max(config.chargeLimit, CGConstants.dischargeFloorPercent) }

    func toggleTopUp() { perform(isTopUpActive ? .stopTopUp : .startTopUp) }
    func toggleDischarge() { perform(isDischargeActive ? .stopDischarge : .startDischarge) }

    /// Stops whatever one-off action is running (Top Up and/or Discharge).
    func stopActiveActions() {
        let topUp = isTopUpActive, discharge = isDischargeActive
        if topUp || helperStatus == nil { perform(.stopTopUp) }
        if discharge || helperStatus == nil { perform(.stopDischarge) }
    }

    func setControlEnabled(_ enabled: Bool) { perform(enabled ? .enableControl : .disableControl) }
}
