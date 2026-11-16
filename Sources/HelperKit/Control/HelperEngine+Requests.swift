import Foundation
import ChargeCore
import ChargeGuardShared

/// IPC request handling. Requests arrive already decoded and authorised (`RequestRouter`).
extension HelperEngine {
    /// History requests are limited to the retained window (14 days).
    static let maxHistoryHours = Int(HistoryStore.retention / 3600)

    /// Read-only requests (open to every local user) never wait for the control queue, so
    /// a flood of them cannot delay sleep handling, signals or the discharge floor: status
    /// comes from the published snapshot and history is parsed on `historyQueue`.
    func handle(_ request: HelperRequest) -> HelperResponse {
        switch request.kind {
        case .ping, .getStatus:
            switch publishedRead() {
            case .success(let status): return HelperResponse(ok: true, status: status)
            case .failure(let failure): return .failure(failure.message)
            }
        case .getHistory:
            if case .failure(let failure) = publishedRead() { return .failure(failure.message) }
            return history(hours: request.historyHours)
        case .setConfig, .command, .resetDefaults:
            return handleMutating(request)
        }
    }

    private func handleMutating(_ request: HelperRequest) -> HelperResponse {
        onQueue {
            guard isRunning else { return .failure("The helper is not running") }
            guard !isStopped else { return .failure("The helper is shutting down") }
            switch request.kind {
            case .ping, .getStatus, .getHistory:
                return .failure("Internal error: \(request.kind.rawValue) is not a mutating request")
            case .setConfig:
                guard let config = request.config else { return .failure("setConfig needs a config") }
                return applyConfig(config)
            case .command:
                guard let command = request.command else { return .failure("command needs a command name") }
                return runCommand(command, value: request.value)
            case .resetDefaults:
                return resetToDefaults()
            }
        }
    }

    // MARK: Reads

    private func history(hours requested: Int?) -> HelperResponse {
        let hours = min(max(requested ?? 24, 1), Self.maxHistoryHours)
        let since = env.clock.now.addingTimeInterval(-Double(hours) * 3600)
        let history = persistence.history
        return HelperResponse(ok: true, history: historyQueue.sync { history.samples(since: since) })
    }

    // MARK: Config

    /// Replaces the config (clamped with `validated()`). Charge-limit and master-switch
    /// changes are routed through the controller first, so they have the same side effects
    /// as the equivalent commands (debounce reset, holds and active routines cleared).
    private func applyConfig(_ requested: ChargeConfig) -> HelperResponse {
        let new = requested.validated()
        let old = config
        let changed = ConfigDiff.changedKeys(from: old, to: new)
        guard !changed.isEmpty else { return HelperResponse(ok: true, status: currentStatus) }

        let now = env.clock.now
        let reading = currentReading()
        var scratch = old
        var events: [ControlEvent] = []
        if old.controlEnabled != new.controlEnabled {
            events += env.policy.apply(new.controlEnabled ? .enableControl : .disableControl, value: nil,
                                       config: &scratch, state: &state, reading: reading,
                                       capabilities: actuator.capabilities, now: now).events
        }
        if old.chargeLimit != new.chargeLimit {
            events += env.policy.apply(.setLimit, value: new.chargeLimit, config: &scratch, state: &state,
                                       reading: reading, capabilities: actuator.capabilities, now: now).events
        }
        config = new
        saveConfig()
        logger.info("config updated: \(changed.joined(separator: ", "))")
        for event in events { logger.info("event: \(event)") }
        evaluateLocked(.config, force: false)
        return HelperResponse(ok: true, status: currentStatus)
    }

    // MARK: Commands

    private func runCommand(_ command: HelperCommand, value rawValue: Int?) -> HelperResponse {
        if command == .reapply {
            // Purely a hardware concern: rewrite every value now.
            evaluateLocked(.reapply, force: true)
            return HelperResponse(ok: true, status: currentStatus)
        }
        let value: Int?
        switch command {
        case .setLimit:
            guard let rawValue else {
                logger.warn("command setLimit rejected: no value")
                return .failure("setLimit needs a value between \(CGConstants.minimumChargeLimit) and \(CGConstants.maximumChargeLimit)")
            }
            value = min(max(rawValue, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
        case .pauseCharging:
            value = rawValue.map { min(max($0, 1), 24 * 60) }
        default:
            value = rawValue
        }

        let result = performCommand(command, value: value, reading: currentReading(), now: env.clock.now)
        let label = command.rawValue + (value.map { "(\($0))" } ?? "")
        if result.ok {
            logger.info("command \(label) accepted" + (result.message.map { ": \($0)" } ?? ""))
        } else {
            logger.warn("command \(label) rejected: \(result.message ?? "no reason given")")
        }
        for event in result.events { logger.info("event: \(event)") }
        // Apply the consequences right away so the returned status is current.
        evaluateLocked(.command, force: false)
        guard result.ok else { return .failure(result.message ?? "The helper rejected \(command.rawValue)") }
        return HelperResponse(ok: true, status: currentStatus)
    }

    // MARK: Reset

    /// Factory reset: hardware back to macOS defaults, default config, fresh controller
    /// state (keeping what is known about the hardware and the last calibration date), then
    /// a forced evaluation under the default config.
    private func resetToDefaults() -> HelperResponse {
        logger.info("resetting configuration and state to defaults")
        actuator.restoreDefaults(state: &state)
        macOSLimit.restoreOriginal(reason: "reset to defaults", now: env.clock.now, force: true)
        if env.assertion.isHeld { env.assertion.release() }
        var fresh = ControllerState()
        fresh.appliedChargingEnabled = state.appliedChargingEnabled
        fresh.appliedAdapterEnabled = state.appliedAdapterEnabled
        fresh.appliedLED = state.appliedLED
        fresh.appliedLowPowerMode = state.appliedLowPowerMode
        fresh.lastCalibrationDate = state.lastCalibrationDate
        fresh.wasPluggedIn = state.wasPluggedIn
        state = fresh
        config = ChargeConfig()
        saveConfig()
        evaluateLocked(.reset, force: true)
        return HelperResponse(ok: true, status: currentStatus)
    }

    /// A fresh battery reading for command validation (nil without a battery).
    func currentReading() -> BatteryReading? {
        let snapshot = env.battery.snapshot()
        return snapshot.hasBattery ? snapshot.reading : nil
    }
}

/// Names of the config fields that differ, for terse "config updated: …" log lines.
enum ConfigDiff {
    static func changedKeys(from old: ChargeConfig, to new: ChargeConfig) -> [String] {
        guard old != new else { return [] }
        let encoder = JSONEncoder()
        guard let a = try? encoder.encode(old), let b = try? encoder.encode(new),
              let left = (try? JSONSerialization.jsonObject(with: a)) as? [String: Any],
              let right = (try? JSONSerialization.jsonObject(with: b)) as? [String: Any] else {
            return ["config"]
        }
        let keys = Set(left.keys).union(right.keys).sorted()
        let changed = keys.filter { key in
            switch (left[key] as? NSObject, right[key] as? NSObject) {
            case let (l?, r?): return !l.isEqual(r)
            case (nil, nil): return false
            default: return true
            }
        }
        // Equal-looking JSON can still differ (e.g. reordered schedule weekdays).
        return changed.isEmpty ? ["schedules"] : changed
    }
}
