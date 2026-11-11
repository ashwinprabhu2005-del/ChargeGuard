import Foundation
import BatteryKit

/// Everything that triggers evaluations: the periodic timer, macOS power-source change
/// notifications and system sleep/wake. All callbacks are delivered on the engine's queue.
final class ControlLoopDriver {
    private let engine: HelperEngine
    private let interval: TimeInterval
    private let logger: HelperLogger
    private let observesSystemEvents: Bool

    private var timer: DispatchSourceTimer?
    private var powerSourceMonitor: PowerSourceMonitor?
    private var sleepWakeMonitor: SleepWakeMonitor?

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
        if sleepWake.start() { sleepWakeMonitor = sleepWake }
    }

    func stop() {
        timer?.cancel()
        timer = nil
        powerSourceMonitor?.stop()
        powerSourceMonitor = nil
        sleepWakeMonitor?.stop()
        sleepWakeMonitor = nil
    }
}
