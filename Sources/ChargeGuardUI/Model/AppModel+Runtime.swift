import Foundation
import ChargeGuardShared
import BatteryKit

/// Mutable, non-observed bookkeeping for a live `AppModel` (timers, debounce tasks, request
/// generations…). `AppModel` is a frozen contract that cannot gain stored properties from
/// extensions, so this state lives in a side table keyed by the model's identity.
///
/// Only live models (`isPreview == false`) ever touch this; in practice that is
/// `AppModel.shared`, which lives for the whole process, so the table never needs pruning.
@MainActor
final class AppModelRuntime {
    private static var table: [ObjectIdentifier: AppModelRuntime] = [:]

    static func of(_ model: AppModel) -> AppModelRuntime {
        let key = ObjectIdentifier(model)
        if let rt = table[key] { return rt }
        let rt = AppModelRuntime()
        table[key] = rt
        return rt
    }

    // MARK: Lifecycle
    var started = false
    /// True while `loadPrefs()` assigns the stored preferences (suppresses side effects).
    var loadingPrefs = false
    /// True while a preference is being reverted programmatically (e.g. failed login item).
    var suppressPrefSideEffects = false

    // MARK: Polling
    var pollTimer: Timer?
    var pollInterval: TimeInterval = 0
    var popoverVisible = false
    var windowVisible = false
    var refreshInFlight = false
    var refreshQueued = false
    var powerMonitor: PowerSourceMonitor?
    var observers: [NSObjectProtocol] = []
    var coalescedRefreshTask: Task<Void, Never>?

    // MARK: Helper connection
    /// Consecutive transient failures while the helper was connected (tolerates one blip).
    var consecutiveFailures = 0
    /// The helper was reachable at least once during this app session.
    var everConnected = false
    /// Install/uninstall in progress: an unreachable helper is expected, do not notify.
    var expectingHelperDowntime = false
    /// Locally detected capabilities (read-only SMC probe), used when the helper is absent.
    var localCapabilities: HardwareCapabilities?
    var localCapabilitiesTask: Task<Void, Never>?

    // MARK: Config sync
    /// Incremented on every local edit of `config`. A helper reply only replaces the local
    /// config if no edit happened since its request was sent (prevents clobbering).
    var configGeneration = 0
    /// Pending debounced push (nil when nothing is waiting).
    var configPushTask: Task<Void, Never>?
    var configPushInFlight = false
    /// Another push was requested while one was in flight; send the latest config afterwards.
    var configPushAgain = false

    // MARK: Misc
    var lastConflictCheck: Date = .distantPast
    var errorClearTask: Task<Void, Never>?
    /// Recent user-initiated commands (to avoid notifying about things the user just did).
    var recentUserCommands: [HelperCommand: Date] = [:]

    func userRecentlyRan(_ commands: [HelperCommand], within seconds: TimeInterval = 15) -> Bool {
        let now = Date()
        return commands.contains { cmd in
            guard let t = recentUserCommands[cmd] else { return false }
            return now.timeIntervalSince(t) < seconds
        }
    }

    var hasPendingConfigEdits: Bool { configPushTask != nil || configPushInFlight || configPushAgain }
}

extension AppModel {
    var runtime: AppModelRuntime { AppModelRuntime.of(self) }

    /// The socket client used for every app → helper request.
    var helperClient: HelperClient { HelperClient(timeout: 4) }
}
