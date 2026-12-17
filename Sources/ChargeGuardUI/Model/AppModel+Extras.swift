import Foundation
import AppKit
import UserNotifications
import ChargeGuardShared

// Smaller pieces of derived state: notification permission, the daily health log, time
// estimates that respect the charge limit, and which helper files are installed.

/// What macOS allows for ChargeGuard's notifications.
enum NotificationAuthorization: Equatable, Sendable {
    case unknown
    /// Not asked yet (the prompt appears when a notification toggle is on).
    case notDetermined
    case allowed
    /// Turned off for ChargeGuard in System Settings › Notifications.
    case denied
    /// Not running from an app bundle (e.g. `swift run`): notifications can't be delivered.
    case unavailable
}

/// One line of the helper's health.csv.
struct HealthLogEntry: Equatable, Sendable {
    var date: Date
    var cycleCount: Int
    var maxCapacitymAh: Int
    var designCapacitymAh: Int
    var healthPercent: Double

    /// Parses `yyyy-MM-dd,cycles,max,design,health`; nil for the header or malformed lines.
    init?(csvLine line: String) {
        let parts = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count >= 5, let date = Self.dayFormatter.date(from: parts[0]),
              let cycles = Int(parts[1]), let max = Int(parts[2]), let design = Int(parts[3]),
              let health = Double(parts[4]), health.isFinite, health > 0 else { return nil }
        self.init(date: date, cycleCount: cycles, maxCapacitymAh: max, designCapacitymAh: design, healthPercent: health)
    }

    init(date: Date, cycleCount: Int, maxCapacitymAh: Int, designCapacitymAh: Int, healthPercent: Double) {
        self.date = date
        self.cycleCount = cycleCount
        self.maxCapacitymAh = maxCapacitymAh
        self.designCapacitymAh = designCapacitymAh
        self.healthPercent = healthPercent
    }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// All entries of a health.csv text, oldest first (one per day; the last line of a day wins).
    static func parse(_ text: String) -> [HealthLogEntry] {
        var byDay: [Date: HealthLogEntry] = [:]
        text.enumerateLines { line, _ in
            if let entry = HealthLogEntry(csvLine: line) { byDay[entry.date] = entry }
        }
        return byDay.values.sorted { $0.date < $1.date }
    }
}

/// A remaining-time estimate and what it counts down to.
struct TimeEstimate: Equatable, Sendable {
    enum Target: Equatable, Sendable {
        /// Charging toward the charge limit.
        case limit(Int)
        case full
        case empty
        /// Forced discharge down to this percentage.
        case discharge(Int)
    }

    let minutes: Int
    let target: Target

    /// Short caption under the number ("To 80%").
    var caption: String {
        switch target {
        case .limit(let p), .discharge(let p): return "To \(p)%"
        case .full: return "To full"
        case .empty: return "Remaining"
        }
    }

    /// Follows a duration in a sentence ("42 min until 80%").
    var phrase: String {
        switch target {
        case .limit(let p), .discharge(let p): return "until \(p)%"
        case .full: return "until full"
        case .empty: return "remaining"
        }
    }

    /// Longer explanation for a stat tile.
    var footnote: String {
        switch target {
        case .limit(let p): return "Until the \(p)% limit"
        case .full: return "Until fully charged"
        case .empty: return "Until empty at current use"
        case .discharge(let p): return "Until discharged to \(p)%"
        }
    }
}

extension AppModel {

    // MARK: Time remaining

    /// Time until the next milestone that actually applies: the charge limit while charging
    /// toward it, 100% during Top Up / calibration / without a limit, the discharge target
    /// during a forced discharge, and empty on battery. nil when unknown.
    var timeEstimate: TimeEstimate? {
        Self.timeEstimate(battery: battery, mode: mode, percent: controlPercent,
                          limit: isControlActive && config.hasLimit ? config.chargeLimit : nil,
                          dischargeTarget: dischargeTarget)
    }

    static func timeEstimate(battery b: BatterySnapshot, mode: ControlMode, percent p: Int,
                             limit: Int?, dischargeTarget: Int) -> TimeEstimate? {
        func valid(_ m: Int?) -> Int? {
            guard let m, m > 0, m < 60 * 48 else { return nil }
            return m
        }
        let capacity = Double(b.maxCapacitymAh)
        if mode == .discharging || mode == .lowering {
            // Energy above the target over the current drain (nil while nothing drains yet).
            let watts = -b.batteryPowerW
            guard p > dischargeTarget, watts > 0.5, capacity > 0, b.voltageV > 0 else { return nil }
            let wh = Double(p - dischargeTarget) / 100 * capacity * b.voltageV / 1000
            return valid(Int((wh / watts * 60).rounded())).map { TimeEstimate(minutes: $0, target: .discharge(dischargeTarget)) }
        }
        if b.isCharging {
            if mode == .charging, let limit, limit < 100, p < limit {
                // Below ~80% a Li-ion cell charges at near-constant current, so the current
                // charge rate extrapolates well; macOS's own estimate is for 100%.
                let milliamps = b.amperageA * 1000
                if milliamps > 50, capacity > 0 {
                    let mAh = Double(limit - p) / 100 * capacity
                    if let m = valid(Int((mAh / milliamps * 60).rounded())) { return TimeEstimate(minutes: m, target: .limit(limit)) }
                }
                if let full = valid(b.timeToFullMinutes), p < 100 {
                    let scaled = Double(full) * Double(limit - p) / Double(100 - p)
                    if let m = valid(Int(scaled.rounded())) { return TimeEstimate(minutes: m, target: .limit(limit)) }
                }
                return nil
            }
            return valid(b.timeToFullMinutes).map { TimeEstimate(minutes: $0, target: .full) }
        }
        if !b.externalConnected && !b.adapterPhysicallyConnected {
            return valid(b.timeToEmptyMinutes).map { TimeEstimate(minutes: $0, target: .empty) }
        }
        return nil
    }

    // MARK: Notifications permission

    func refreshNotificationAuthorization() {
        guard !isPreview else { return }
        guard NotificationManager.shared.isAvailable else {
            if notificationAuthorization != .unavailable { notificationAuthorization = .unavailable }
            return
        }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let value: NotificationAuthorization
            switch settings.authorizationStatus {
            case .notDetermined: value = .notDetermined
            case .denied: value = .denied
            case .authorized, .provisional, .ephemeral: value = .allowed
            @unknown default: value = .unknown
            }
            Task { @MainActor in
                guard let self, self.notificationAuthorization != value else { return }
                self.notificationAuthorization = value
            }
        }
    }

    // MARK: Health log

    /// Reads health.csv (world-readable) in the background. Cheap; called at launch and when
    /// the dashboard appears.
    func loadHealthHistory() {
        guard !isPreview else { return }
        let path = CGConstants.healthLogPath
        Task { [weak self] in
            let entries = await Task.detached(priority: .utility) { () -> [HealthLogEntry] in
                guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
                return HealthLogEntry.parse(text)
            }.value
            guard let self, entries != self.healthHistory else { return }
            self.healthHistory = entries
        }
    }

    // MARK: Installed helper files

    /// Any file the helper installer puts in place exists (even if the helper isn't running).
    var helperArtifactsInstalled: Bool {
        let fm = FileManager.default
        return [CGConstants.launchDaemonPlistPath, CGConstants.helperInstallPath, CGConstants.cliInstallPath]
            .contains { fm.fileExists(atPath: $0) }
    }
}

// MARK: - Preview helpers (UI snapshots)

extension AppModel {
    /// Preview models only: simulate another charge manager.
    public func setPreviewConflict(installed: Bool, running: Bool) {
        guard isPreview else { return }
        conflictingToolDetected = installed || running
        conflictingToolRunning = running
        conflictPlistDate = installed ? Date(timeIntervalSince1970: 1_700_000_000) : nil
    }

    /// Preview models only: a Mac whose firmware has no charging-inhibit key (adapter mode),
    /// with Bypass on or off and macOS's Charge Limit available (or not).
    public func setPreviewAdapterMode(bypass: Bool, limit: Int, macOSLimitAvailable: Bool = true) {
        guard isPreview else { return }
        capabilities.chargingScheme = .adapterOnly
        config.bypassMode = bypass
        config.chargeLimit = limit
        guard var status = helperStatus else { return }
        status.capabilities.chargingScheme = .adapterOnly
        status.config.bypassMode = bypass
        status.config.chargeLimit = limit
        status.macOSLimit = macOSLimitAvailable
            ? MacOSLimitStatus(supported: true, wanted: bypass ? limit : nil, active: bypass ? [limit, limit] : [],
                               verified: bypass, managed: bypass, originalLimit: bypass ? 100 : nil)
            : MacOSLimitStatus(supported: false)
        status.fullChargeSkip = FullChargeSkipStatus()
        helperStatus = status
    }

    /// Preview models only: "Skip macOS's full charges" on, waiting for a restart or in force.
    public func setPreviewFullChargeSkip(needsRestart: Bool) {
        guard isPreview else { return }
        config.skipMacOSFullCharges = true
        helperStatus?.config.skipMacOSFullCharges = true
        helperStatus?.fullChargeSkip = FullChargeSkipStatus(stored: true, needsRestart: needsRestart)
    }

    /// Preview models only: style `lastError` as a refusal ("Not now") or a failure.
    public func setPreviewErrorIsRefusal(_ refusal: Bool) {
        guard isPreview else { return }
        lastErrorIsRefusal = refusal
    }
}

// MARK: - Development checks (ui-snapshots --sync-e2e)

extension AppModel {
    /// Runs a `chargeguard://` URL as if it had been opened.
    public func handleURLForTesting(_ url: URL) -> Bool { URLCommandHandler.handle(url, model: self) }

    /// Stops timers and observers of a live model created for a check.
    public func stopForTesting() { stopImpl() }
}

// MARK: - macOS Charge Limit / hardware support

extension AppModel {
    /// The macOS Charge Limit (System Settings › Battery, macOS 26.4+) when it is below 100%:
    /// macOS then stops charging there whatever ChargeGuard decides, and Top Up and
    /// calibration are refused. nil when it is 100%, unknown or the helper is not connected.
    var systemChargeLimitBelowFull: Int? {
        guard let limit = helperStatus?.reading?.systemChargeLimit, limit < 100 else { return nil }
        // With Bypass that limit is ChargeGuard's own (kept in step with its limit).
        if let config = helperStatus?.config, config.bypassActive, limit == config.chargeLimit { return nil }
        return limit
    }

    /// Why charge limiting is unavailable on this Mac, in the helper's words when it gave one.
    var chargeLimitingUnavailableReason: String {
        capabilities.unsupportedReason
            ?? "No supported charging keys were found on this Mac, so the charge limit can’t be enforced."
    }
}

