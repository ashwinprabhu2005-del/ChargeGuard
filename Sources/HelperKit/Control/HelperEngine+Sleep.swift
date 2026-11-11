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
            let now = env.clock.now
            let snapshot = env.battery.snapshot()
            var decision: ControlDecision
            if snapshot.hasBattery {
                decision = env.policy.sleepDecision(config: config, state: &state, reading: snapshot.reading,
                                                    capabilities: actuator.capabilities, now: now)
            } else {
                decision = .noBattery
            }
            // Defence in depth on top of the controller's own rule: never sleep with the
            // adapter input disabled — nothing would stop the discharge while asleep.
            decision.adapterEnabled = true
            decision.preventIdleSleep = false

            let outcome = actuator.apply(decision, to: &state, force: true)
            updateError(.hardware, outcome.errorSummary)
            if env.assertion.isHeld { env.assertion.release() }
            persistStateIfChanged()
            for event in decision.events { logger.info("event: \(event)") }
            logger.info("system will sleep: charging \(HardwareActuator.onOff(decision.chargingEnabled)), " +
                        "adapter on, LED \(decision.led.rawValue)")
            lastDecision = decision
            lastSnapshot = snapshot
            rebuildStatus(now: now)
        }
    }

    /// After wake the SMC may have reset values, so everything is re-applied.
    func systemDidWake() {
        onQueue {
            guard isRunning, !isStopped else { return }
            logger.info("system woke: re-applying hardware state")
            evaluateLocked(.wake, force: true)
        }
    }
}
