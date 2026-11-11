import Foundation
import AppKit
import ChargeGuardShared
import BatteryKit
import SMCKit

// Core lifecycle of the live model: start, refresh (battery + helper status) and how helper
// replies are folded into the observable state. Config pushes and commands live in
// AppModel+Config.swift, timers in AppModel+Polling.swift.
extension AppModel {

    // MARK: Start / stop

    func startImpl() {
        let rt = runtime
        guard !rt.started else { return }
        rt.started = true

        restoreUnsyncedConfig()
        applyAllPreferenceSideEffects()
        NotificationManager.shared.configure(model: self)
        if prefs.anyNotificationEnabled { NotificationManager.shared.requestAuthorizationIfNeeded() }

        detectLocalCapabilities()
        installSystemObservers()
        reschedulePolling()
        Task { await refreshImpl() }
    }

    /// Stops timers and observers. Never talks to the helper: quitting the app must not change
    /// how the battery is managed.
    func stopImpl() {
        let rt = runtime
        rt.pollTimer?.invalidate()
        rt.pollTimer = nil
        rt.powerMonitor?.stop()
        rt.powerMonitor = nil
        for o in rt.observers {
            NotificationCenter.default.removeObserver(o)
            NSWorkspace.shared.notificationCenter.removeObserver(o)
        }
        rt.observers.removeAll()
        rt.started = false
    }

    // MARK: Refresh

    func refreshImpl() async {
        let rt = runtime
        // Coalesce overlapping refreshes: one runs, at most one more is queued behind it.
        if rt.refreshInFlight {
            rt.refreshQueued = true
            return
        }
        rt.refreshInFlight = true
        repeat {
            rt.refreshQueued = false
            await refreshOnce()
        } while rt.refreshQueued
        rt.refreshInFlight = false
    }

    private func refreshOnce() async {
        // IOKit + SMC reads take a few milliseconds; keep them off the main thread.
        let snapshot = await Task.detached(priority: .utility) { BatteryReader.snapshot() }.value
        if snapshot != battery { battery = snapshot }

        let generation = runtime.configGeneration
        do {
            let response = try await helperClient.sendAsync(.status)
            guard let status = response.status else {
                throw HelperClientError.protocolError("missing status")
            }
            applyHelperStatus(status, requestGeneration: generation)
        } catch {
            handleHelperFailure(error)
        }

        checkForConflictingTools()
        statusItemNeedsUpdate?()
    }

    // MARK: Applying helper replies

    /// Folds a status reply into the model. The local `config` is only replaced when the user
    /// has not edited it since the request was sent and no push is pending — otherwise the
    /// (older) helper copy would overwrite fresh, not-yet-sent edits.
    func applyHelperStatus(_ status: HelperStatus, requestGeneration: Int) {
        let rt = runtime
        let previous = helperStatus
        let wasConnected = helperConnection.isConnected

        rt.consecutiveFailures = 0
        rt.everConnected = true
        if previous != status { helperStatus = status }
        if capabilities != status.capabilities { capabilities = status.capabilities }

        let outdated = status.helperVersion != CGConstants.helperVersion
            || status.protocolVersion != CGConstants.protocolVersion
        let connection: HelperConnection = outdated ? .outdated(installed: status.helperVersion) : .connected
        if helperConnection != connection { helperConnection = connection }

        if !wasConnected, let pending = loadUnsyncedConfig() {
            // The helper just became reachable and the user changed settings while it was not:
            // their edits win. Push them instead of adopting the helper's copy.
            if config != pending { config = pending }
            rt.configGeneration &+= 1
            Task { await flushConfigPush() }
        } else if !rt.hasPendingConfigEdits, rt.configGeneration == requestGeneration, config != status.config {
            config = status.config
        }

        NotificationManager.shared.process(previous: previous, current: status, model: self)
        statusItemNeedsUpdate?()
    }

    /// Maps a failed request to a connection state. A single transient failure while
    /// connected is tolerated so the UI does not flicker on one slow reply.
    func handleHelperFailure(_ error: Error) {
        let rt = runtime
        let wasConnected = helperConnection.isConnected
        let newState: HelperConnection

        switch error {
        case HelperClientError.notInstalled:
            if FileManager.default.fileExists(atPath: CGConstants.launchDaemonPlistPath) {
                // launchd job present but no socket: crashed, starting up, or being restarted.
                newState = .error("The helper is installed but not running. It normally restarts within a few seconds.")
            } else {
                newState = .notInstalled
            }
        case HelperClientError.timeout, HelperClientError.connectionFailed, HelperClientError.protocolError:
            rt.consecutiveFailures += 1
            if wasConnected && rt.consecutiveFailures < 2 { return }
            newState = .error((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)
        case HelperClientError.helperError(let message):
            // The helper answered, it just refused: it is reachable.
            reportError(message)
            return
        default:
            newState = .error(error.localizedDescription)
        }

        if helperConnection != newState { helperConnection = newState }
        if helperStatus != nil { helperStatus = nil }
        if let local = rt.localCapabilities, capabilities != local { capabilities = local }

        if wasConnected && !rt.expectingHelperDowntime {
            NotificationManager.shared.helperBecameUnreachable(model: self)
        }
        statusItemNeedsUpdate?()
    }

    // MARK: Local capability detection

    /// Read-only SMC probe so the UI can show what this Mac supports before the helper exists.
    func detectLocalCapabilities() {
        let rt = runtime
        guard rt.localCapabilities == nil, rt.localCapabilitiesTask == nil else { return }
        rt.localCapabilitiesTask = Task { [weak self] in
            let caps = await Task.detached(priority: .utility) {
                ChargingHardware.detectCapabilities(smc: SMC.shared)
            }.value
            guard let self else { return }
            let rt = self.runtime
            rt.localCapabilities = caps
            rt.localCapabilitiesTask = nil
            if !self.helperConnection.isConnected, self.capabilities != caps { self.capabilities = caps }
        }
    }

    // MARK: Errors

    /// Shows `message` in the error banner and clears it after a while unless replaced.
    func reportError(_ message: String, autoClearAfter seconds: TimeInterval = 12) {
        let rt = runtime
        lastError = message
        rt.errorClearTask?.cancel()
        rt.errorClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.lastError == message else { return }
            self.lastError = nil
        }
    }
}
