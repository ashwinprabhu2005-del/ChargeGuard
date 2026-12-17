import Foundation
import ChargeCore
import ChargeGuardShared
import BatteryKit

/// The control loop. Owns config/state and is the only component that changes hardware.
///
/// Concurrency: all mutable state is confined to the serial `queue`. Every entry point hops
/// onto it (or runs inline when already on it — timer, power-source, sleep/wake and signal
/// callbacks are all delivered on this queue), so evaluations, IPC requests and sleep
/// handling never interleave. Read-only IPC requests do not touch the queue: status is
/// served from a snapshot published after every change, history from `historyQueue`.
final class HelperEngine: HelperRequestHandling {
    enum Trigger: String {
        case startup, timer, wake, command, config, reset, reapply
        case powerSource = "power-source"
    }

    /// Where the system is in a sleep cycle.
    enum SleepPhase: String {
        /// Normal operation.
        case awake
        /// After `kIOMessageSystemWillSleep` until the next wake notification. Evaluations
        /// that still run (just before the system sleeps, or after a wake whose notification
        /// has not been delivered yet) apply the sleep-safe decision.
        case asleep
        /// Maintenance wake (display off, lid usually closed): the sleep-safe decision stays
        /// in force until the system is fully awake.
        case darkWake
    }

    /// Lifecycle as seen by IPC readers.
    private enum Lifecycle {
        case starting, running, stopped
    }

    /// Evaluations in `.asleep` after which a missed wake notification is assumed and the
    /// wake state is checked directly (the timer does not run while the Mac sleeps).
    static let missedWakeEvaluations = 6

    let queue: DispatchQueue
    let env: HelperEnvironment
    let persistence: HelperPersistence
    let actuator: HardwareActuator
    let lowPower: LowPowerModeManager
    /// macOS's own Charge Limit, set for Bypass.
    let macOSLimit: MacOSLimitManager
    /// Keeps macOS from ordering full charges, when the user asked for that.
    let gaugeCheck: GaugeCheckManager
    var logger: HelperLogger { env.logger }

    private let queueKey = DispatchSpecificKey<UInt8>()
    /// Serialises history.csv parsing for IPC readers, off the control queue.
    let historyQueue = DispatchQueue(label: "com.chargeguard.helper.history", qos: .utility)

    // MARK: Published snapshot (thread-safe)

    private let publishLock = NSLock()
    private var publishedStatus: HelperStatus
    private var publishedLifecycle = Lifecycle.starting

    // MARK: Queue-confined state

    var config: ChargeConfig
    var state: ControllerState
    var lastSavedState: ControllerState
    var errors = ErrorRegistry()
    var lastDecision: ControlDecision?
    var lastSnapshot: BatterySnapshot?
    var currentStatus: HelperStatus {
        didSet { publish() }
    }
    let startedAt: Date
    var lastHistorySampleAt: Date?
    var lastTrimAt: Date?
    var isRunning = false {
        didSet { publish() }
    }
    var isStopped = false {
        didSet { publish() }
    }
    var evaluationPending = false
    var sleepPhase = SleepPhase.awake
    var evaluationsWhileAsleep = 0
    /// Whether an adapter was physically connected at the previous evaluation, and when that last changed.
    var adapterWasConnected: Bool?
    var adapterChangedAt: Date?

    /// For this long after a plug or unplug the SMC's adapter-input reading means nothing (see
    /// `HardwareActuator.apply(adapterSettled:)`).
    static let plugSettleTime: TimeInterval = 30
    /// Why the latest discharge/calibration was ended automatically (see `updateProgressNotice`).
    var progressNotice: (message: String, at: Date)?

    init(environment: HelperEnvironment, persistence: HelperPersistence, config: ChargeConfig,
         state: ControllerState, queue: DispatchQueue? = nil) {
        self.queue = queue ?? DispatchQueue(label: "com.chargeguard.helper.control", qos: .utility)
        env = environment
        self.persistence = persistence
        actuator = HardwareActuator(hardware: environment.hardware, logger: environment.logger,
                                    timing: environment.actuatorTiming,
                                    conflictingTool: environment.conflictingTool)
        lowPower = LowPowerModeManager(controller: environment.lowPowerMode, dryRun: environment.dryRun,
                                       logger: environment.logger,
                                       baselinePath: persistence.paths.lowPowerBaselinePath)
        macOSLimit = MacOSLimitManager(controller: environment.macOSLimit,
                                       memoryPath: persistence.paths.macOSLimitMemoryPath,
                                       dryRun: environment.dryRun,
                                       info: { environment.logger.info($0) },
                                       warn: { environment.logger.warn($0) },
                                       findLegacy: environment.legacyLimitMemory)
        gaugeCheck = GaugeCheckManager(controller: environment.gaugeCheck,
                                       memoryPath: persistence.paths.gaugeCheckMemoryPath,
                                       dryRun: environment.dryRun,
                                       info: { environment.logger.info($0) },
                                       warn: { environment.logger.warn($0) })
        self.config = config.validated()
        self.state = state
        lastSavedState = state
        startedAt = environment.clock.now
        let initial = HelperStatus(dryRun: environment.dryRun, capabilities: environment.hardware.capabilities,
                                   config: self.config, state: state, mode: .disabled,
                                   statusMessage: "Starting…", startedAt: startedAt, updatedAt: startedAt)
        currentStatus = initial
        publishedStatus = initial
        self.queue.setSpecific(key: queueKey, value: 1)
    }

    /// Runs `body` on the control queue; inline when already there (no deadlock).
    func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try body() }
        return try queue.sync(execute: body)
    }

    /// Thread-safe snapshot of the latest status (never waits for the control queue).
    var status: HelperStatus {
        publishLock.lock()
        defer { publishLock.unlock() }
        return publishedStatus
    }

    /// Status for IPC readers, or the reason there is none.
    func publishedRead() -> Result<HelperStatus, HelperFailure> {
        publishLock.lock()
        defer { publishLock.unlock() }
        switch publishedLifecycle {
        case .starting: return .failure(HelperFailure("The helper is not running"))
        case .stopped: return .failure(HelperFailure("The helper is shutting down"))
        case .running: return .success(publishedStatus)
        }
    }

    private func publish() {
        let lifecycle: Lifecycle = isStopped ? .stopped : (isRunning ? .running : .starting)
        publishLock.lock()
        publishedStatus = currentStatus
        publishedLifecycle = lifecycle
        publishLock.unlock()
    }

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
            if caps.limitsViaAdapter, config.bypassActive {
                logger.info("no charging-inhibit SMC key on this firmware: Bypass is on, so macOS's Charge Limit " +
                            "holds the battery and the adapter stays on")
            } else if caps.limitsViaAdapter {
                logger.info("no charging-inhibit SMC key on this firmware: holding the limit with the adapter input " +
                            "(adapter mode: input off at the limit, back on a few percent lower)")
            } else if !caps.supportsChargeLimit {
                logger.warn("no charging-control SMC key found: charge limiting is unavailable on this Mac")
            }
            if let tool = env.conflictingTool() {
                logger.warn("\(tool) is running: two tools writing the same SMC keys will fight; " +
                            "changes made by another tool are detected, corrected and reported")
            }
            prepareHistory(now: env.clock.now)
            evaluateLocked(.startup, force: true)
        }
    }

    /// Restores macOS defaults (adapter on, charging on, LED system, the user's own Low
    /// Power Mode settings), releases the power assertion and saves state. Idempotent; later
    /// requests are refused. Returns false when the adapter or charging could not be
    /// confirmed back on.
    @discardableResult
    func shutdown(reason: String) -> Bool {
        onQueue {
            guard !isStopped else { return true }
            isStopped = true
            guard isRunning else {
                // Stopped before the first evaluation (e.g. SIGTERM during startup). This
                // instance has written nothing yet, but a previous instance that crashed or
                // was killed may have left the adapter disabled: restoring is idempotent.
                logger.info("stopping before the first evaluation (\(reason)): restoring macOS defaults")
                return actuator.restoreDefaults(state: &state)
            }
            logger.info("shutting down (\(reason)): restoring macOS defaults")
            let restored = actuator.restoreDefaults(state: &state)
            if env.assertion.isHeld {
                env.assertion.release()
                logger.info("released power assertion")
            }
            persistStateIfChanged()
            lowPower.restoreUserSettings(now: env.clock.now, reason: "helper stopping", force: true)
            if !restored {
                logger.error("SHUTDOWN WITHOUT macOS DEFAULTS: the adapter or charging could not be turned back on; " +
                             "restart the Mac if the battery does not charge or keeps discharging on the charger")
                updateError(.hardware, "Could not restore macOS charging defaults while stopping")
            }
            rebuildStatus(now: env.clock.now)
            return restored
        }
    }

    /// macOS reported a time-zone change: schedules and log timestamps follow it.
    func timeZoneDidChange() {
        onQueue {
            NSTimeZone.resetSystemTimeZone()
            logger.timeZoneDidChange()
            logger.info("time zone is now \(TimeZone.current.identifier); schedules follow the new local time")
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

    func evaluateLocked(_ trigger: Trigger, force requestedForce: Bool) {
        guard isRunning, !isStopped else { return }
        var force = requestedForce
        if sleepPhase != .awake, resumeIfFullyAwake() { force = true }
        // Asleep or in a dark wake: never discharge, never hold the Mac awake.
        let sleepSafe = sleepPhase != .awake

        let now = env.clock.now
        let snapshot = env.battery.snapshot()
        let reading: BatteryReading? = snapshot.hasBattery ? snapshot.reading : nil
        let caps = actuator.capabilities

        var events = runDueSchedules(now: now, reading: reading, capabilities: caps)
        var decision: ControlDecision
        if let reading {
            decision = sleepSafe
                ? env.policy.sleepDecision(config: config, state: &state, reading: reading, capabilities: caps, now: now)
                : env.policy.evaluate(config: config, state: &state, reading: reading, capabilities: caps, now: now)
        } else {
            decision = .noBattery
        }
        if sleepSafe {
            decision.adapterEnabled = true
            decision.preventIdleSleep = false
        }
        events += decision.events

        let reclaimLED = trigger == .startup || trigger == .reapply || trigger == .reset
        let outcome = actuator.apply(decision, to: &state, force: force, now: now, reclaimLED: reclaimLED,
                                     attributeExternalChanges: !sleepSafe,
                                     adapterSettled: adapterIsSettled(snapshot, now: now))
        updateError(.hardware, outcome.errorSummary)
        updateError(.conflict, actuator.conflictWarning(now: now))
        // A sleeping Mac is not supervised, and macOS keeps enforcing the limit it was given.
        if !sleepSafe {
            updateMacOSLimit(now: now, capabilities: caps, reading: reading)
            gaugeCheck.update(wanted: config.skipsMacOSFullCharges, now: now)
        }
        updateProgressNotice(decision.events, now: now)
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

    /// An adapter is connected and was neither plugged in nor out during the last `plugSettleTime`.
    /// Called once per evaluation: it also tracks the plug state.
    func adapterIsSettled(_ snapshot: BatterySnapshot, now: Date) -> Bool {
        guard snapshot.hasBattery else { return true }
        let connected = snapshot.adapterPhysicallyConnected
        if let before = adapterWasConnected, before != connected { adapterChangedAt = now }
        adapterWasConnected = connected
        guard connected else { return false }
        guard let changedAt = adapterChangedAt else { return true }
        let elapsed = now.timeIntervalSince(changedAt)
        return elapsed < 0 || elapsed >= Self.plugSettleTime
    }

    /// Bypass: brings macOS's own Charge Limit in line with ChargeGuard's limit (and puts the
    /// user's own limit back when Bypass ends).
    private func updateMacOSLimit(now: Date, capabilities: HardwareCapabilities, reading: BatteryReading?) {
        let wanted = MacOSLimitPolicy.wanted(config: config, state: state, capabilities: capabilities)
        // macOS only sees a charger while the cable is in and ChargeGuard has not cut the adapter
        // input (discharge, pause, heat protection); without one it drops its limit.
        let inputCut = state.appliedAdapterEnabled == false || reading?.adapterInputDisabled == true
        let chargerVisible = !inputCut && (reading?.pluggedIn ?? true)
        macOSLimit.update(wanted: wanted, chargerVisible: chargerVisible,
                          suspendedByMacOS: reading?.macOSChargingToFull == true, now: now)
        updateError(.macOSLimit, macOSLimit.problem)
    }

    /// While asleep or in a dark wake: switches back to `.awake` (returning true, so the
    /// caller re-applies everything) once the system is fully awake.
    private func resumeIfFullyAwake() -> Bool {
        switch sleepPhase {
        case .awake:
            return false
        case .asleep:
            evaluationsWhileAsleep += 1
            guard evaluationsWhileAsleep >= Self.missedWakeEvaluations else { return false }
            logger.warn("no wake notification after \(evaluationsWhileAsleep) evaluations; checking the wake state directly")
            return enterWakePhase()
        case .darkWake:
            guard env.powerState?.isFullWake() != false else { return false }
            sleepPhase = .awake
            logger.info("system is fully awake: resuming normal charge control")
            return true
        }
    }

    /// Sets `.awake` or `.darkWake` from the current wake state. Returns true for a full
    /// wake (or an unknown state, treated as one).
    @discardableResult
    func enterWakePhase() -> Bool {
        evaluationsWhileAsleep = 0
        if env.powerState?.isFullWake() == false {
            if sleepPhase != .darkWake {
                logger.info("dark wake (maintenance): keeping the adapter on; discharge and sleep prevention " +
                            "resume on a full wake")
            }
            sleepPhase = .darkWake
            return false
        }
        sleepPhase = .awake
        return true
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

    /// Charging/adapter values come from the latest SMC read when there is one, so the app
    /// shows what the hardware really does (not only what was last written).
    func rebuildStatus(now: Date) {
        let decision = lastDecision ?? ControlDecision(mode: .disabled, message: "Starting…")
        let hardware = actuator.hardware
        let caps = actuator.capabilities
        let charging = caps.hasChargingKey
            ? actuator.observedChargingEnabled ?? state.appliedChargingEnabled ?? hardware.readChargingEnabled()
            : nil
        let adapter = caps.supportsDischarge
            ? actuator.observedAdapterEnabled ?? state.appliedAdapterEnabled ?? hardware.readAdapterEnabled()
            : nil
        currentStatus = HelperStatus(
            helperVersion: CGConstants.helperVersion,
            protocolVersion: CGConstants.protocolVersion,
            dryRun: env.dryRun,
            capabilities: caps,
            config: config,
            state: state,
            mode: decision.mode,
            statusMessage: decision.message,
            chargingEnabled: charging ?? true,
            adapterEnabled: adapter ?? true,
            led: state.appliedLED ?? hardware.readLED() ?? .system,
            sleepPrevented: env.assertion.isHeld,
            lowPowerModeEnabled: lowPower.currentState,
            reading: lastSnapshot.flatMap { $0.hasBattery ? $0.reading : nil },
            lastError: errors.summary,
            macOSLimit: macOSLimit.status,
            fullChargeSkip: gaugeCheck.status,
            startedAt: startedAt,
            updatedAt: now)
    }

    /// How long the reason for an automatically ended discharge/calibration stays in
    /// `lastError` (it also clears as soon as a new discharge or calibration starts).
    static let progressNoticeDuration: TimeInterval = 60 * 60

    /// A discharge that ChargeCore ended because the level stopped dropping, or a calibration
    /// it cancelled, otherwise looks like a normal finish in the status (only the mode changes).
    /// Only evaluation events count: cancellations by a command are the user's own doing.
    func updateProgressNotice(_ events: [ControlEvent], now: Date) {
        for event in events {
            switch event {
            case .dischargeStalled:
                progressNotice = ("\(event); the power adapter is on again. Another battery tool may be " +
                                  "re-enabling the adapter.", now)
            case .calibrationCancelled:
                progressNotice = ("\(event)", now)
            default:
                break
            }
        }
        if let notice = progressNotice,
           state.dischargeActive || state.calibration != nil
            || now < notice.at || now.timeIntervalSince(notice.at) >= Self.progressNoticeDuration {
            progressNotice = nil
        }
        updateError(.progress, progressNotice?.message)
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
        let phase = sleepPhase == .awake ? "" : " [\(sleepPhase.rawValue)]"
        logger.debug("eval[\(trigger.rawValue)\(force ? ", forced" : "")]\(phase) \(battery) → \(decision.mode.rawValue): " +
                     "charging \(onOff(decision.chargingEnabled)), adapter \(onOff(decision.adapterEnabled)), " +
                     "LED \(decision.led.rawValue)\(decision.preventIdleSleep ? ", no idle sleep" : "") — \(decision.message)")
    }
}

/// A request that could not be served (message for `HelperResponse.failure`).
struct HelperFailure: Error, Equatable {
    var message: String
    init(_ message: String) { self.message = message }
}
