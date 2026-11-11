import Foundation
import ChargeCore
import ChargeGuardShared

/// Persistence side of the control loop: state/config saves, history samples, the daily
/// health line and history trimming.
extension HelperEngine {
    static let trimInterval: TimeInterval = 24 * 3600

    func persistStateIfChanged() {
        guard state != lastSavedState else { return }
        do {
            try persistence.saveState(state)
            lastSavedState = state
            updateError(.persistence, nil)
        } catch {
            updateError(.persistence, "Could not save state.json: \(error.localizedDescription)")
        }
    }

    func saveConfig() {
        do {
            try persistence.saveConfig(config)
            updateError(.persistence, nil)
        } catch {
            updateError(.persistence, "Could not save config.json: \(error.localizedDescription)")
        }
    }

    /// Creates history.csv if needed, trims it and remembers the newest sample so a restart
    /// does not write samples closer together than `historyInterval`.
    func prepareHistory(now: Date) {
        do {
            try persistence.history.prepare()
        } catch {
            updateError(.history, "Could not create history.csv: \(error.localizedDescription)")
        }
        trimHistoryIfDue(now: now)
        lastHistorySampleAt = persistence.history.lastSampleTime()
    }

    func recordHistory(snapshot: BatterySnapshot, decision: ControlDecision, now: Date) {
        guard config.historyEnabled, snapshot.hasBattery else { return }
        // A clock that moved backwards (manual change) records immediately.
        if let last = lastHistorySampleAt, now >= last, now.timeIntervalSince(last) < env.historyInterval { return }
        let sample = HistorySample(time: now, percent: snapshot.percent, hardwarePercent: snapshot.hardwarePercent,
                                   temperatureC: snapshot.temperatureC, batteryPowerW: snapshot.batteryPowerW,
                                   systemPowerW: snapshot.systemPowerW, pluggedIn: snapshot.reading.pluggedIn,
                                   mode: decision.mode)
        do {
            try persistence.history.append(sample)
            lastHistorySampleAt = now
            updateError(.history, nil)
        } catch {
            updateError(.history, "Could not write history.csv: \(error.localizedDescription)")
        }
    }

    func recordHealth(snapshot: BatterySnapshot, now: Date) {
        do {
            if try persistence.health.recordIfNeeded(snapshot, now: now, calendar: env.calendar) {
                logger.info("health: \(snapshot.cycleCount) cycles, \(snapshot.maxCapacitymAh)/\(snapshot.designCapacitymAh) mAh " +
                            "(\(String(format: "%.1f", snapshot.healthPercent))%)")
            }
            updateError(.healthLog, nil)
        } catch {
            updateError(.healthLog, "Could not write health.csv: \(error.localizedDescription)")
        }
    }

    /// Trims history.csv to the retention window on startup and then once a day.
    func trimHistoryIfDue(now: Date) {
        if let last = lastTrimAt, now >= last, now.timeIntervalSince(last) < Self.trimInterval { return }
        lastTrimAt = now
        do {
            let removed = try persistence.history.trim(now: now)
            if removed > 0 { logger.info("history: removed \(removed) samples older than 14 days") }
        } catch {
            updateError(.history, "Could not trim history.csv: \(error.localizedDescription)")
        }
    }
}
