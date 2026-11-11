import Foundation
import BatteryKit
#if canImport(Darwin)
import Darwin
import notify
#endif

/// Everything that triggers evaluations: the periodic timer, macOS power-source change
/// notifications, system sleep/wake and time-zone changes. All callbacks are delivered on
/// the engine's queue.
final class ControlLoopDriver {
    /// Posted by macOS when the system time zone changes (notify_keys.h).
    static let timeZoneNotification = "com.apple.system.timezone"

    private let engine: HelperEngine
    private let interval: TimeInterval
    private let logger: HelperLogger
    private let observesSystemEvents: Bool

    private var timer: DispatchSourceTimer?
    private var powerSourceMonitor: PowerSourceMonitor?
    private var sleepWakeMonitor: SleepWakeMonitor?
    private var timeZoneToken: Int32?

    init(engine: HelperEngine, interval: TimeInterval, logger: HelperLogger, observesSystemEvents: Bool) {
        self.engine = engine
        self.interval = max(0.1, interval)
        self.logger = logger
        self.observesSystemEvents = observesSystemEvents
    }

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: engine.queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .seconds(1))
        timer.setEventHandler { [weak engine] in engine?.evaluate(.timer) }
        timer.resume()
        self.timer = timer

        guard observesSystemEvents else { return }
        let powerSource = PowerSourceMonitor(queue: engine.queue) { [weak engine] in
            engine?.requestEvaluation(.powerSource)
        }
        powerSource.start()
        powerSourceMonitor = powerSource

        let sleepWake = SleepWakeMonitor(queue: engine.queue, logger: logger,
                                         willSleep: { [weak engine] in engine?.systemWillSleep() },
                                         didWake: { [weak engine] in engine?.systemDidWake() })
        if sleepWake.start() {
            sleepWakeMonitor = sleepWake
        } else {
            engine.sleepHandlingUnavailable()
        }

        var token: Int32 = 0
        let status = notify_register_dispatch(Self.timeZoneNotification, &token, engine.queue) { [weak engine] _ in
            engine?.timeZoneDidChange()
        }
        if status == 0 {
            timeZoneToken = token
        } else {
            logger.warn("could not watch for time-zone changes (notify status \(status)); schedules use the zone " +
                        "from startup until the helper restarts")
        }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        powerSourceMonitor?.stop()
        powerSourceMonitor = nil
        sleepWakeMonitor?.stop()
        sleepWakeMonitor = nil
        if let timeZoneToken { notify_cancel(timeZoneToken) }
        timeZoneToken = nil
    }
}
