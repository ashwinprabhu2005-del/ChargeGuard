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
    /// The popover settings page (with its live preview) is showing.
    var popoverPreviewVisible = false
    /// The one-second sampling loop; exists only while its numbers are on screen.
    var liveTask: Task<Void, Never>?
    var refreshInFlight = false
    var refreshQueued = false
    /// Priority for the queued rerun: user-visible if any coalesced request was.
    var refreshQueuedUserInitiated = false
    var powerMonitor: PowerSourceMonitor?
    var observers: [NSObjectProtocol] = []
    var coalescedRefreshTask: Task<Void, Never>?

    // MARK: Helper connection
    /// Consecutive transient failures while the helper was connected (tolerates one blip).
    var consecutiveFailures = 0
    /// The helper was reachable at least once during this app session.
    var everConnected = false
    /// The last helper refusal reported from a poll (not re-reported every poll).
    var lastReportedPollError: String?
    /// Install/uninstall in progress: an unreachable helper is expected, do not notify.
    var expectingHelperDowntime = false
    /// Locally detected capabilities (read-only SMC probe), used when the helper is absent.
    var localCapabilities: HardwareCapabilities?
    var localCapabilitiesTask: Task<Void, Never>?

    // MARK: Config sync
    /// Incremented on every local change of `config` that is not tracked in `pendingEdits`
    /// (commands mirrored locally, confirmed pushes). A helper reply only replaces the local
    /// config if nothing changed since its request was sent (prevents stale replies from
    /// undoing newer state).
    var configGeneration = 0
    /// Pending debounced push (nil when nothing is waiting).
    var configPushTask: Task<Void, Never>?
    /// The push loop currently talking to the helper (nil when idle). Commands await it so
    /// app → helper changes arrive in order.
    var configPushRunner: Task<Void, Never>?
    /// More edits arrived while a push was in flight; send again afterwards.
    var configPushAgain = false
    /// Fields the user changed that the helper has not confirmed yet.
    var pendingEdits = PendingConfigEdits()
    /// The helper's config as last confirmed by the helper itself (nil until it answered).
    var helperConfig: ChargeConfig?
    /// Config read from the helper's world-readable config.json at launch (display baseline
    /// until the helper answers).
    var savedConfig: ChargeConfig?

    // MARK: Misc
    /// `openMainWindow` was called before the app delegate installed its handler.
    var pendingWindowRequest = false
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

    var isPushingConfig: Bool { configPushTask != nil || configPushRunner != nil }
}

extension AppModel {
    var runtime: AppModelRuntime { AppModelRuntime.of(self) }

    /// The socket client used for every app → helper request.
    var helperClient: HelperClient { HelperClient(timeout: 4) }
}
