import Foundation
import IOKit.ps
import notify

/// Listens for powerd's notify(3) power-source notifications.
///
/// `notify_register_dispatch` delivers on a DispatchQueue, so unlike
/// `IOPSNotificationCreateRunLoopSource` this works in the helper daemon's serial queue without a
/// run loop. powerd usually posts several names for a single event (e.g. plugging in fires
/// ".source", ".attach" and the catch-all name), so callbacks are coalesced: the handler runs
/// once, `coalesceInterval` after the first notification of a burst.
final class PowerSourceMonitorImpl: @unchecked Sendable {

    /// powerd notification names. All but ".percent" are public constants in IOPowerSources.h;
    /// ".percent" is posted by powerd on percentage changes but has no SDK constant.
    /// Registering for a name that is never posted is harmless.
    static let powerSourceNotifications: [String] = [
        kIOPSNotifyAnyPowerSource,                 // "com.apple.system.powersources": any change
        kIOPSNotifyPowerSource,                    // ".source": switched between AC and battery
        kIOPSNotifyAttach,                         // ".attach": a power source attached/detached
        "com.apple.system.powersources.percent",   // percentage changed
        kIOPSNotifyTimeRemaining,                  // ".timeremaining": time estimate changed
        ChargeToFullOverride.notification,         // macOS starts or stops charging to full
    ]

    private let queue: DispatchQueue
    private let handler: () -> Void
    private let notificationNames: [String]
    private let coalesceInterval: DispatchTimeInterval

    private let lock = NSLock()
    private var tokens: [Int32] = []
    /// Incremented on every start/stop so callbacks from a previous registration are ignored.
    private var generation: UInt64 = 0
    private var firePending = false

    convenience init(queue: DispatchQueue, handler: @escaping () -> Void) {
        self.init(queue: queue, notificationNames: Self.powerSourceNotifications,
                  coalesceInterval: .milliseconds(250), handler: handler)
    }

    /// Designated initializer; tests use private notification names they can post themselves
    /// (posting the "com.apple.system." names requires root).
    init(queue: DispatchQueue, notificationNames: [String], coalesceInterval: DispatchTimeInterval,
         handler: @escaping () -> Void) {
        self.queue = queue
        self.handler = handler
        self.notificationNames = notificationNames
        self.coalesceInterval = coalesceInterval
    }

    deinit {
        // No lock needed: nothing else can reference `self` any more. Pending coalesced
        // callbacks hold only a weak reference and become no-ops.
        tokens.forEach { notify_cancel($0) }
    }

    var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return !tokens.isEmpty
    }

    /// Idempotent: a second call while running does nothing.
    func start() {
        lock.lock(); defer { lock.unlock() }
        guard tokens.isEmpty else { return }
        generation &+= 1
        firePending = false
        let currentGeneration = generation
        for name in notificationNames {
            var token: Int32 = 0
            let status = notify_register_dispatch(name, &token, queue) { [weak self] _ in
                self?.notificationReceived(generation: currentGeneration)
            }
            if status == NOTIFY_STATUS_OK { tokens.append(token) }
        }
    }

    /// Idempotent: cancels all registrations and drops a pending coalesced callback.
    func stop() {
        lock.lock(); defer { lock.unlock() }
        tokens.forEach { notify_cancel($0) }
        tokens.removeAll()
        generation &+= 1
        firePending = false
    }

    // MARK: Coalescing (runs on `queue`)

    private func notificationReceived(generation g: UInt64) {
        lock.lock()
        guard g == generation, !tokens.isEmpty, !firePending else { lock.unlock(); return }
        firePending = true
        lock.unlock()
        queue.asyncAfter(deadline: .now() + coalesceInterval) { [weak self] in
            self?.fireCoalesced(generation: g)
        }
    }

    private func fireCoalesced(generation g: UInt64) {
        lock.lock()
        // A stop()/start() in between invalidates this callback; leave the newer state alone.
        guard g == generation, firePending else { lock.unlock(); return }
        firePending = false
        lock.unlock()
        handler()
    }
}
