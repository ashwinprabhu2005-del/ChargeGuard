import Foundation
import ChargeGuardShared

// Config synchronisation and commands.
//
// The UI edits `config` locally (instant feedback) and the change is pushed to the helper
// after a 300 ms pause. The app records WHICH fields the user changed (`pendingEdits`) and
// only ever sends those fields on top of the helper's latest config, so an edit made while
// the helper is unreachable cannot overwrite settings the user never touched. Pending fields
// stay pending (and are retried after every successful status) until the helper confirms
// them; they survive app restarts in UserDefaults.
//
// Pushes are serialised by one runner task; commands wait for it, so app → helper changes
// reach the helper in the order the user made them.
extension AppModel {
    static let pendingEditsKey = "config.pending.v2"
    /// Pre-1.0.1 format: a whole config. Unsafe to replay (it would reset every untouched
    /// field), so it is discarded at launch.
    static let legacyUnsyncedConfigKey = "config.unsynced.v1"
    static let configPushDelay: UInt64 = 300_000_000 // ns

    // MARK: Local edits

    /// Called by `updateConfig` after the local config changed from `old`.
    func configEdited(from old: ChargeConfig) {
        let rt = runtime
        let keys = ConfigFields.changedKeys(from: old, to: config)
        rt.pendingEdits.record(keys, values: config, baseline: rt.helperConfig ?? rt.savedConfig)
        persistPendingEdits()
        pushConfigDebounced()
    }

    // MARK: Debounced push

    func pushConfigDebounced() {
        let rt = runtime
        rt.configPushTask?.cancel()
        rt.configPushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: AppModel.configPushDelay)
            guard !Task.isCancelled, let self else { return }
            self.runtime.configPushTask = nil
            await self.flushConfigPush()
        }
    }

    /// Sends the pending fields now (cancelling a pending debounce) and returns once the
    /// helper answered. If a push is already running, it sends again afterwards.
    func flushConfigPush() async {
        let rt = runtime
        rt.configPushTask?.cancel()
        rt.configPushTask = nil
        if let running = rt.configPushRunner {
            rt.configPushAgain = true
            await running.value
            return
        }
        let runner = Task { [weak self] in
            guard let self else { return }
            await self.runConfigPushes()
            self.runtime.configPushRunner = nil
        }
        rt.configPushRunner = runner
        await runner.value
    }

    /// Waits until every edit made so far has been sent (used before commands).
    func awaitConfigPushes() async {
        let rt = runtime
        if rt.configPushTask != nil {
            await flushConfigPush()
        } else if let running = rt.configPushRunner {
            await running.value
        }
    }

    private func runConfigPushes() async {
        let rt = runtime
        while true {
            rt.configPushAgain = false
            guard !rt.pendingEdits.isEmpty else { return }

            // Build on the helper's current config; ask for it if the app has none yet.
            if rt.helperConfig == nil {
                let generation = rt.configGeneration
                do {
                    let response = try await helperClient.sendAsync(.status)
                    guard let status = response.status else { throw HelperClientError.protocolError("missing status") }
                    applyHelperStatus(status, requestGeneration: generation)
                } catch {
                    handleHelperFailure(error)
                    return
                }
                guard rt.helperConfig != nil else { return }
                continue
            }
            guard let remote = rt.helperConfig else { return }

            let sent = rt.pendingEdits
            let outgoing = sent.applied(onto: remote, from: config)
            do {
                let response = try await helperClient.sendAsync(.set(outgoing))
                rt.pendingEdits.settle(sent)
                persistPendingEdits()
                if let status = response.status {
                    // A confirmed push: replies requested before it are now stale.
                    rt.configGeneration &+= 1
                    applyHelperStatus(status, requestGeneration: rt.configGeneration)
                }
                if rt.configPushAgain { continue }
                return
            } catch HelperClientError.helperError(let message) {
                // The helper refused (e.g. not an administrator): show its copy again.
                rt.pendingEdits.settle(sent)
                persistPendingEdits()
                rt.configGeneration &+= 1
                if let remote = rt.helperConfig {
                    let shown = rt.pendingEdits.applied(onto: remote, from: config)
                    if shown != config { config = shown }
                }
                reportError("The helper rejected the new settings: \(message)", refusal: true)
                if rt.configPushAgain { continue }
                return
            } catch HelperClientError.notInstalled {
                // Kept in `pendingEdits`; sent as soon as the helper answers again.
                persistPendingEdits()
                return
            } catch {
                // Timed out or connection failed: the helper may even have applied it. Keep
                // the fields pending; the next successful status settles or resends them.
                persistPendingEdits()
                reportError("Couldn't save settings to the helper yet — ChargeGuard will retry: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)")
                return
            }
        }
    }

    /// Retries pending fields after a successful status (no-op while a push is underway).
    func retryPendingEditsIfNeeded() {
        let rt = runtime
        guard !rt.pendingEdits.isEmpty, !rt.isPushingConfig else { return }
        rt.configPushTask = Task { [weak self] in
            guard let self else { return }
            self.runtime.configPushTask = nil
            await self.flushConfigPush()
        }
    }

    // MARK: Folding helper replies into the local config

    /// Adopts the helper's config for every field the user has not changed locally.
    func adoptHelperConfig(_ remote: ChargeConfig) {
        let rt = runtime
        rt.helperConfig = remote
        let hadPending = !rt.pendingEdits.isEmpty
        let (shown, dropped) = rt.pendingEdits.reconcile(remote: remote, local: config,
                                                          remoteSavedAt: { Self.savedConfigModificationDate() })
        if hadPending { persistPendingEdits() }
        if shown != config { config = shown }
        if !dropped.isEmpty {
            reportError("A newer change made outside the app (Terminal, Shortcuts or a schedule) replaced your unsaved edit.",
                        refusal: true)
        }
        retryPendingEditsIfNeeded()
    }

    /// When the helper last saved config.json (nil when unreadable).
    static func savedConfigModificationDate() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: CGConstants.configPath))?[.modificationDate] as? Date
    }

    // MARK: Persistence

    func persistPendingEdits() {
        let rt = runtime
        guard !isPreview else { return }
        if rt.pendingEdits.isEmpty {
            UserDefaults.standard.removeObject(forKey: Self.pendingEditsKey)
            return
        }
        var record = rt.pendingEdits
        record.values = config
        rt.pendingEdits.values = config
        if let data = try? JSONEncoder().encode(record) {
            UserDefaults.standard.set(data, forKey: Self.pendingEditsKey)
        }
    }

    func clearPendingEdits() {
        runtime.pendingEdits = PendingConfigEdits()
        UserDefaults.standard.removeObject(forKey: Self.pendingEditsKey)
    }

    /// At launch: show the helper's saved config (world-readable config.json) and the
    /// user's still-pending edits on top, until the helper answers.
    func restoreLocalConfig() {
        let rt = runtime
        UserDefaults.standard.removeObject(forKey: Self.legacyUnsyncedConfigKey)
        if let data = FileManager.default.contents(atPath: CGConstants.configPath),
           let saved = try? IPCCodec.decoder.decode(ChargeConfig.self, from: data) {
            rt.savedConfig = saved.validated()
        }
        if let data = UserDefaults.standard.data(forKey: Self.pendingEditsKey),
           let pending = try? JSONDecoder().decode(PendingConfigEdits.self, from: data), !pending.isEmpty {
            rt.pendingEdits = pending
        }
        let base = rt.savedConfig ?? config
        let shown = rt.pendingEdits.isEmpty ? base : rt.pendingEdits.applied(onto: base, from: rt.pendingEdits.values)
        if shown != config { config = shown }
    }

    // MARK: Commands

    func performImpl(_ command: HelperCommand, value: Int?) {
        let rt = runtime
        rt.recentUserCommands[command] = Date()

        // Commands that change the config are mirrored locally right away so the UI responds
        // instantly. They are also recorded as pending fields: if the helper cannot be
        // reached, exactly those fields are sent once it can.
        let mirroredKeys = applyCommandLocally(command, value: value)
        let revision = rt.pendingEdits.latestRevision
        if !mirroredKeys.isEmpty {
            rt.configGeneration &+= 1
            persistPendingEdits()
        }

        Task { [weak self] in
            guard let self else { return }
            // Preserve ordering: earlier config edits must reach the helper first.
            await self.awaitConfigPushes()
            let generation = self.runtime.configGeneration
            do {
                let response = try await self.helperClient.sendAsync(.run(command, value: value))
                self.settleMirrored(mirroredKeys, revision: revision)
                if let status = response.status {
                    self.applyHelperStatus(status, requestGeneration: generation)
                }
                if command == .reapply { self.confirmReapply() }
            } catch HelperClientError.notInstalled {
                if mirroredKeys.isEmpty {
                    self.reportError("Install the ChargeGuard helper to use “\(Self.title(for: command))”.")
                }
                // Mirrored changes stay pending and are sent when the helper is back.
            } catch HelperClientError.helperError(let message) {
                self.settleMirrored(mirroredKeys, revision: revision)
                self.runtime.configGeneration &+= 1
                self.reportError(message, refusal: true)
            } catch {
                self.reportError((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
            }
            await self.refreshImpl()
        }
    }

    /// How long the "Re-apply" buttons confirm that it worked.
    static let reapplyConfirmationSeconds: Double = 4

    /// Re-applying changes nothing to see when all is well, so the button says that it happened.
    func confirmReapply() {
        let stamp = Date()
        reapplyConfirmedAt = stamp
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.reapplyConfirmationSeconds * 1_000_000_000))
            guard let self, self.reapplyConfirmedAt == stamp else { return }
            self.reapplyConfirmedAt = nil
        }
    }

    private func settleMirrored(_ keys: Set<String>, revision: Int) {
        guard !keys.isEmpty else { return }
        runtime.pendingEdits.settle(keys: keys, ifRevisionAtMost: revision)
        persistPendingEdits()
    }

    /// Mirrors config-changing commands into the local config. Returns the changed fields.
    @discardableResult
    private func applyCommandLocally(_ command: HelperCommand, value: Int?) -> Set<String> {
        var c = config
        let keys: Set<String>
        switch command {
        case .setLimit:
            guard let value else { return [] }
            c.chargeLimit = value
            keys = ["chargeLimit"]
        case .enableControl:
            c.controlEnabled = true
            keys = ["controlEnabled"]
        case .disableControl:
            c.controlEnabled = false
            keys = ["controlEnabled"]
        default:
            return []
        }
        c = c.validated()
        if c != config { config = c }
        let rt = runtime
        rt.pendingEdits.record(keys, values: config, baseline: rt.helperConfig ?? rt.savedConfig)
        return keys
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
    var isCalibrationActive: Bool { helperStatus?.state.calibration != nil }

    var isChargingPaused: Bool {
        if let until = helperStatus?.state.pauseChargingUntil { return until > Date() }
        return mode == .paused
    }

    /// Discharge stops at the limit, never below the safety floor.
    var dischargeTarget: Int { max(config.chargeLimit, CGConstants.dischargeFloorPercent) }

    /// Percentage the helper uses for decisions (macOS or hardware %, per config).
    var controlPercent: Int {
        config.useHardwarePercentage ? Int(battery.hardwarePercent.rounded()) : battery.percent
    }

    /// Charge control is switched on AND the helper is there to enforce it.
    var isControlActive: Bool { isHelperReady && config.controlEnabled }

    /// Whether starting a discharge can succeed right now (the helper refuses otherwise).
    var canStartDischarge: Bool { dischargeUnavailableReason == nil }

    /// Why Discharge can't start right now; nil when it can (or is already running).
    var dischargeUnavailableReason: String? {
        if isDischargeActive { return nil }
        if !isHelperReady { return "Install the helper to discharge" }
        if !config.controlEnabled { return "Turn charge control on first" }
        if !capabilities.supportsDischarge { return "This Mac doesn't support forced discharge" }
        if !config.hasLimit { return "Set a limit below 100% first" }
        if battery.hasBattery && controlPercent <= dischargeTarget {
            return "Already at or below your \(dischargeTarget)% limit"
        }
        return nil
    }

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
