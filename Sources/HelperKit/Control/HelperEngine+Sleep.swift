import Foundation
import ChargeCore
import ChargeGuardShared

/// System sleep/wake handling. Both methods are called on the control queue by
/// `SleepWakeMonitor`; `systemWillSleep` must finish its SMC writes before returning
/// because the monitor acknowledges the sleep (IOAllowPowerChange) right afterwards.
extension HelperEngine {
    func systemWillSleep() {
        onQueue {
            guard isRunning, !isStopped else { return }
            // First, before any snapshot, decision or file work: never sleep with the adapter
            // input disabled — nothing would stop the discharge while asleep. Retried for a
            // few seconds, well inside the kernel's sleep-acknowledgement budget.
            let adapterOn = actuator.ensureAdapterEnabled(state: &state)
            if env.assertion.isHeld { env.assertion.release() }
            // Back to sleep from a maintenance wake: the sleep values were applied and
            // reconciled with the SMC during the dark wake, so only differences are written.
            let force = sleepPhase != .darkWake
            sleepPhase = .asleep
            evaluationsWhileAsleep = 0

            let now = env.clock.now
            let snapshot = env.battery.snapshot()
            var decision: ControlDecision
            if snapshot.hasBattery {
                decision = env.policy.sleepDecision(config: config, state: &state, reading: snapshot.reading,
                                                    capabilities: actuator.capabilities, now: now)
            } else {
                decision = .noBattery
            }
            // Defence in depth on top of the controller's own rule.
            decision.adapterEnabled = true
            decision.preventIdleSleep = false

            let outcome = actuator.apply(decision, to: &state, force: force, now: now, attributeExternalChanges: false)
            var problems = outcome.errors
            if !adapterOn {
                problems.insert("Could not turn the power adapter back on before sleep: the Mac may discharge while asleep",
                                at: 0)
            }
            // Cleared by the first evaluation after wake that applies everything cleanly.
            updateError(.hardware, problems.isEmpty ? nil : problems.joined(separator: "; "))
            persistStateIfChanged()
            for event in decision.events { logger.info("event: \(event)") }
            logger.info("system will sleep: charging \(HardwareActuator.onOff(decision.chargingEnabled)), " +
                        "adapter \(adapterOn ? "on" : "NOT CONFIRMED ON"), LED \(decision.led.rawValue)")
            lastDecision = decision
            lastSnapshot = snapshot
            rebuildStatus(now: now)
        }
    }

    /// After a full wake the SMC may have reset values, so everything is re-applied. A dark
    /// (maintenance) wake keeps the sleep-safe state: adapter on, no sleep prevention, no
    /// LED changes; values that changed during sleep are corrected without a full rewrite.
    func systemDidWake() {
        onQueue {
            guard isRunning, !isStopped else { return }
            if enterWakePhase() {
                logger.info("system woke: re-applying hardware state")
                evaluateLocked(.wake, force: true)
            } else {
                evaluateLocked(.wake, force: false)
            }
        }
    }

    /// `IORegisterForSystemPower` failed: the helper cannot re-enable the adapter before
    /// sleep, which `HelperStatus.lastError` reports.
    func sleepHandlingUnavailable() {
        onQueue {
            updateError(.sleep, "Sleep/wake notifications are unavailable: a discharge could continue while the Mac sleeps")
            rebuildStatus(now: env.clock.now)
        }
    }
}
