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

        restoreLocalConfig()
        applyAllPreferenceSideEffects()
        NotificationManager.shared.configure(model: self)
        // First launch: onboarding asks at its end, once the user knows what they are for.
        if prefs.onboardingCompleted && prefs.anyNotificationEnabled {
            NotificationManager.shared.requestAuthorizationIfNeeded()
        }
        refreshNotificationAuthorization()
        loadHealthHistory()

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

    /// - Parameter background: a timer poll nobody is waiting for; its helper request runs at
    ///   utility QoS instead of user-initiated.
    func refreshImpl(background: Bool = false) async {
        let rt = runtime
        // Coalesce overlapping refreshes: one runs, at most one more is queued behind it.
        if rt.refreshInFlight {
            rt.refreshQueued = true
            if !background { rt.refreshQueuedUserInitiated = true }
            return
        }
        rt.refreshInFlight = true
        var qos: DispatchQoS.QoSClass = background ? .utility : .userInitiated
        repeat {
            rt.refreshQueued = false
            await refreshOnce(qos: qos)
            qos = rt.refreshQueuedUserInitiated ? .userInitiated : .utility
            rt.refreshQueuedUserInitiated = false
        } while rt.refreshQueued
        rt.refreshInFlight = false
    }

    private func refreshOnce(qos: DispatchQoS.QoSClass) async {
        // IOKit + SMC reads take a few milliseconds; keep them off the main thread.
        let snapshot = await Task.detached(priority: .utility) { BatteryReader.snapshot() }.value
        // Every reading has a new timestamp and jittery electrical values; only publish it
        // when something visible changed, so idle views are not re-rendered every poll.
        if !snapshot.isDisplayEquivalent(to: battery) { battery = snapshot }

        let generation = runtime.configGeneration
        do {
            let response = try await helperClient.sendAsync(.status, qos: qos)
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
        rt.lastReportedPollError = nil
        if previous != status { helperStatus = status }
        if capabilities != status.capabilities { capabilities = status.capabilities }

        let outdated = status.helperVersion != CGConstants.helperVersion
            || status.protocolVersion != CGConstants.protocolVersion
        let connection: HelperConnection = outdated ? .outdated(installed: status.helperVersion) : .connected
        if helperConnection != connection { helperConnection = connection }

        if rt.configGeneration == requestGeneration {
            // Fields the user changed and the helper has not confirmed stay as the user set
            // them; everything else follows the helper (CLI, Shortcuts, schedules...).
            adoptHelperConfig(status.config)
        } else if rt.helperConfig == nil || !wasConnected {
            // A stale reply for the local copy, but still the best baseline for pushes.
            rt.helperConfig = status.config
            retryPendingEditsIfNeeded()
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
            if Self.isProtocolRejection(message) {
                // An older helper that can't talk to this app: offer the update.
                newState = .outdated(installed: Self.olderHelperLabel)
                break
            }
            // The helper answered, it just refused: it is reachable. Report a repeated
            // refusal once rather than on every poll.
            if rt.lastReportedPollError != message {
                rt.lastReportedPollError = message
                reportError(message)
            }
            return
        default:
            newState = .error(error.localizedDescription)
        }

        if helperConnection != newState { helperConnection = newState }
        if case .outdated = newState {
            statusItemNeedsUpdate?()
            return
        }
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
    func reportError(_ message: String, autoClearAfter seconds: TimeInterval = 12, refusal: Bool = false) {
        let rt = runtime
        if lastErrorIsRefusal != refusal { lastErrorIsRefusal = refusal }
        lastError = message
        rt.errorClearTask?.cancel()
        rt.errorClearTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.lastError == message else { return }
            self.lastError = nil
        }
    }
}

extension AppModel {
    /// Shown as the installed version when an older helper rejects this app's protocol.
    static let olderHelperLabel = "older version"

    /// The helper's reply to a client that speaks a newer protocol than it does.
    static func isProtocolRejection(_ message: String) -> Bool {
        message.hasPrefix("Unsupported protocol version")
    }
}

extension BatterySnapshot {
    /// True when the two readings look the same at the precision the UI shows: the timestamp
    /// is ignored and electrical values are compared rounded (W to 0.1, V and A to 0.01,
    /// degrees and hardware % to 0.1, cell voltages to 10 mV).
    func isDisplayEquivalent(to other: BatterySnapshot) -> Bool {
        func r(_ v: Double, _ step: Double) -> Double { v.isFinite ? (v / step).rounded() : -1 }
        func r(_ v: Double?, _ step: Double) -> Double? { v.map { r($0, step) } }
        guard r(batteryPowerW, 0.1) == r(other.batteryPowerW, 0.1),
              r(voltageV, 0.01) == r(other.voltageV, 0.01),
              r(amperageA, 0.01) == r(other.amperageA, 0.01),
              r(temperatureC, 0.1) == r(other.temperatureC, 0.1),
              r(hardwarePercent, 0.1) == r(other.hardwarePercent, 0.1),
              r(systemPowerW, 0.1) == r(other.systemPowerW, 0.1),
              r(adapterPowerInW, 0.1) == r(other.adapterPowerInW, 0.1),
              cellVoltagesmV.map({ $0 / 10 }) == other.cellVoltagesmV.map({ $0 / 10 }) else { return false }
        var a = self, b = other
        for s in [\BatterySnapshot.batteryPowerW, \.voltageV, \.amperageA, \.temperatureC, \.hardwarePercent] {
            a[keyPath: s] = 0
            b[keyPath: s] = 0
        }
        a.timestamp = .distantPast; b.timestamp = .distantPast
        a.systemPowerW = nil; b.systemPowerW = nil
        a.adapterPowerInW = nil; b.adapterPowerInW = nil
        a.cellVoltagesmV = []; b.cellVoltagesmV = []
        return a == b
    }
}
