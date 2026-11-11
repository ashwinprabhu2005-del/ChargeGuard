import Foundation
import ChargeCore
import ChargeGuardShared

/// The control loop. Owns config/state and is the only component that changes hardware.
///
/// Concurrency: all mutable state is confined to the serial `queue`. Every entry point hops
/// onto it (or runs inline when already on it — timer, power-source, sleep/wake and signal
/// callbacks are all delivered on this queue), so evaluations, IPC requests and sleep
/// handling never interleave.
final class HelperEngine: HelperRequestHandling {
    enum Trigger: String {
        case startup, timer, wake, command, config, reset, reapply
        case powerSource = "power-source"
    }

    let queue: DispatchQueue
    let env: HelperEnvironment
    let persistence: HelperPersistence
    let actuator: HardwareActuator
    let lowPower: LowPowerModeManager
    var logger: HelperLogger { env.logger }

    private let queueKey = DispatchSpecificKey<UInt8>()

    // MARK: Queue-confined state

    var config: ChargeConfig
    var state: ControllerState
    var lastSavedState: ControllerState
    var errors = ErrorRegistry()
    var lastDecision: ControlDecision?
    var lastSnapshot: BatterySnapshot?
    var currentStatus: HelperStatus
    let startedAt: Date
    var lastHistorySampleAt: Date?
    var lastTrimAt: Date?
    var isRunning = false
    var isStopped = false
    var evaluationPending = false

    init(environment: HelperEnvironment, persistence: HelperPersistence, config: ChargeConfig,
         state: ControllerState, queue: DispatchQueue? = nil) {
        self.queue = queue ?? DispatchQueue(label: "com.chargeguard.helper.control", qos: .utility)
        env = environment
        self.persistence = persistence
        actuator = HardwareActuator(hardware: environment.hardware, logger: environment.logger)
        lowPower = LowPowerModeManager(controller: environment.lowPowerMode, dryRun: environment.dryRun,
                                       logger: environment.logger)
        self.config = config.validated()
        self.state = state
        lastSavedState = state
        startedAt = environment.clock.now
        currentStatus = HelperStatus(dryRun: environment.dryRun, capabilities: environment.hardware.capabilities,
                                     config: self.config, state: state, mode: .disabled,
                                     statusMessage: "Starting…", startedAt: startedAt, updatedAt: startedAt)
        self.queue.setSpecific(key: queueKey, value: 1)
    }

    /// Runs `body` on the control queue; inline when already there (no deadlock).
    func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try body() }
        return try queue.sync(execute: body)
    }

    /// Thread-safe snapshot of the latest status.
    var status: HelperStatus { onQueue { currentStatus } }

    // MARK: Lifecycle

    /// First evaluation with a forced write of every value (the SMC state after a restart
    /// or crash is unknown), plus history housekeeping.
    func start() {
        onQueue {
            guard !isRunning, !isStopped else { return }
            isRunning = true
            let caps = actuator.capabilities
            logger.info("hardware \(caps.modelIdentifier.isEmpty ? "unknown model" : caps.modelIdentifier): " +
                        "charging key \(caps.chargingScheme.rawValue), adapter key \(caps.adapterScheme.rawValue), " +
                        "MagSafe LED \(caps.hasMagSafeLED ? "yes" : "no"), root \(caps.canWrite ? "yes" : "no")" +
                        (env.dryRun ? " [dry-run]" : ""))
            if !caps.supportsChargeLimit {
                logger.warn("no charging-control SMC key found: charge limiting is unavailable on this Mac")
            }
            prepareHistory(now: env.clock.now)
            evaluateLocked(.startup, force: true)
        }
    }

    /// Restores macOS defaults (adapter on, charging on, LED system), releases the power
    /// assertion and saves state. Idempotent; later requests are refused.
    func shutdown(reason: String) {
        onQueue {
            guard !isStopped else { return }
            isStopped = true
            guard isRunning else { return }
            logger.info("shutting down (\(reason)): restoring macOS defaults")
            actuator.restoreDefaults(state: &state)
            if env.assertion.isHeld {
                env.assertion.release()
                logger.info("released power assertion")
            }
            persistStateIfChanged()
            rebuildStatus(now: env.clock.now)
        }
    }

    // MARK: Evaluation

    /// Evaluates now. `force` rewrites every hardware value even if unchanged.
    func evaluate(_ trigger: Trigger, force: Bool = false) {
        onQueue { evaluateLocked(trigger, force: force) }
    }

    /// Coalesces bursts (a plug event produces several power-source notifications) into a
    /// single evaluation shortly afterwards.
    func requestEvaluation(_ trigger: Trigger, delay: TimeInterval = 0.5) {
        queue.async { [weak self] in
            guard let self, !self.evaluationPending else { return }
            self.evaluationPending = true
            self.queue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                self.evaluationPending = false
                self.evaluateLocked(trigger, force: false)
            }
        }
    }

    func evaluateLocked(_ trigger: Trigger, force: Bool) {
        guard isRunning, !isStopped else { return }
        let now = env.clock.now
        let snapshot = env.battery.snapshot()
        let reading: BatteryReading? = snapshot.hasBattery ? snapshot.reading : nil
        let caps = actuator.capabilities

        var events = runDueSchedules(now: now, reading: reading, capabilities: caps)
        let decision: ControlDecision
        if let reading {
            decision = env.policy.evaluate(config: config, state: &state, reading: reading,
                                           capabilities: caps, now: now)
        } else {
            decision = .noBattery
        }
        events += decision.events

        let outcome = actuator.apply(decision, to: &state, force: force)
        updateError(.hardware, outcome.errorSummary)
        updatePowerAssertion(for: decision)
        lowPower.update(config: config, reading: reading, policy: env.policy, state: &state, now: now)
        updateError(.lowPowerMode, lowPower.lastError)

        recordHistory(snapshot: snapshot, decision: decision, now: now)
        recordHealth(snapshot: snapshot, now: now)
        trimHistoryIfDue(now: now)
        persistStateIfChanged()

        for event in events { logger.info("event: \(event)") }
        logEvaluation(trigger, force: force, snapshot: snapshot, decision: decision)
        lastDecision = decision
        lastSnapshot = snapshot
        rebuildStatus(now: now)
    }

    /// Fires due schedule entries through the same command path as the app/CLI.
    private func runDueSchedules(now: Date, reading: BatteryReading?, capabilities: HardwareCapabilities) -> [ControlEvent] {
        let due = env.policy.dueSchedules(config: config, state: &state, now: now, calendar: env.calendar)
        var events: [ControlEvent] = []
        for entry in due {
            let name = ScheduleCommands.displayName(for: entry)
            let (command, value) = ScheduleCommands.command(for: entry)
            let result = performCommand(command, value: value, reading: reading, now: now)
            events.append(.scheduleFired(name))
            events += result.events
            if result.ok {
                logger.info("schedule '\(name)': \(command.rawValue) done")
            } else {
                logger.warn("schedule '\(name)': \(command.rawValue) rejected: \(result.message ?? "no reason given")")
            }
        }
        return events
    }

    /// Applies a command to config/state (no hardware access) and saves a changed config.
    func performCommand(_ command: HelperCommand, value: Int?, reading: BatteryReading?, now: Date) -> CommandResult {
        var newConfig = config
        let result = env.policy.apply(command, value: value, config: &newConfig, state: &state, reading: reading,
                                      capabilities: actuator.capabilities, now: now)
        newConfig = newConfig.validated()
        if newConfig != config {
            config = newConfig
            saveConfig()
        }
        return result
    }

    private func updatePowerAssertion(for decision: ControlDecision) {
        let assertion = env.assertion
        if decision.preventIdleSleep && !assertion.isHeld {
            do {
                try assertion.acquire(reason: "ChargeGuard: \(decision.mode.title)")
                if !env.dryRun { logger.info("preventing idle sleep (\(decision.mode.title))") }
                updateError(.powerAssertion, nil)
            } catch {
                updateError(.powerAssertion, "Could not prevent idle sleep: \(error.localizedDescription)")
            }
        } else if !decision.preventIdleSleep {
            if assertion.isHeld {
                assertion.release()
                if !env.dryRun { logger.info("idle sleep allowed again") }
            }
            updateError(.powerAssertion, nil)
        }
    }

    // MARK: Status & logging

    func rebuildStatus(now: Date) {
        let decision = lastDecision ?? ControlDecision(mode: .disabled, message: "Starting…")
        let hardware = actuator.hardware
        currentStatus = HelperStatus(
            helperVersion: CGConstants.helperVersion,
            protocolVersion: CGConstants.protocolVersion,
            dryRun: env.dryRun,
            capabilities: actuator.capabilities,
            config: config,
            state: state,
            mode: decision.mode,
            statusMessage: decision.message,
            chargingEnabled: state.appliedChargingEnabled ?? hardware.readChargingEnabled() ?? true,
            adapterEnabled: state.appliedAdapterEnabled ?? hardware.readAdapterEnabled() ?? true,
            led: state.appliedLED ?? hardware.readLED() ?? .system,
            sleepPrevented: env.assertion.isHeld,
            lowPowerModeEnabled: lowPower.currentState,
            reading: lastSnapshot.flatMap { $0.hasBattery ? $0.reading : nil },
            lastError: errors.summary,
            startedAt: startedAt,
            updatedAt: now)
    }

    /// Records a subsystem error (or its recovery), logging only on change so a persistent
    /// failure does not flood the log every 10 s.
    func updateError(_ source: ErrorRegistry.Source, _ message: String?) {
        let previous = errors.message(for: source)
        guard errors.set(source, message) else { return }
        if let message {
            logger.error(message)
        } else if let previous {
            logger.info("resolved: \(previous)")
        }
    }

    private func logEvaluation(_ trigger: Trigger, force: Bool, snapshot: BatterySnapshot, decision: ControlDecision) {
        if decision.mode != lastDecision?.mode {
            logger.info("mode \(lastDecision?.mode.rawValue ?? "none") → \(decision.mode.rawValue): \(decision.message)")
        }
        guard logger.verbose else { return }
        let battery: String
        if snapshot.hasBattery {
            let source = snapshot.reading.pluggedIn ? "plugged in" : "on battery"
            battery = "\(snapshot.percent)% (hw \(String(format: "%.1f", snapshot.hardwarePercent))%) \(source)" +
                (snapshot.isCharging ? " charging" : "") +
                ", \(String(format: "%.1f", snapshot.temperatureC))°C, \(String(format: "%+.2f", snapshot.batteryPowerW)) W"
        } else {
            battery = "no battery reading"
        }
        let onOff = HardwareActuator.onOff
        logger.debug("eval[\(trigger.rawValue)\(force ? ", forced" : "")] \(battery) → \(decision.mode.rawValue): " +
                     "charging \(onOff(decision.chargingEnabled)), adapter \(onOff(decision.adapterEnabled)), " +
                     "LED \(decision.led.rawValue)\(decision.preventIdleSleep ? ", no idle sleep" : "") — \(decision.message)")
    }
}
