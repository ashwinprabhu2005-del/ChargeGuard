import Foundation
import Observation
import SwiftUI
import ChargeGuardShared
import BatteryKit
import SMCKit

// CONTRACT FILE — the central observable model used by every view.
// Public property/method SIGNATURES are frozen (page agents code against them).
// Method BODIES are owned by the App Shell agent, who may move logic into extra files
// (e.g. AppModel+Helper.swift, AppModel+Install.swift) but must keep this API.

/// Main-window sidebar pages.
public enum SidebarPage: String, CaseIterable, Identifiable, Hashable, Sendable {
    case dashboard
    case chargeControl, sleepBehavior, energyUse          // Battery Care
    case schedule, shortcuts                              // Automations
    case popover, menubar, other                          // Appearance
    case settings, help                                   // bottom buttons

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .dashboard: return "Dashboard"
        case .chargeControl: return "Charge Control"
        case .sleepBehavior: return "Sleep Behavior"
        case .energyUse: return "Energy Use"
        case .schedule: return "Schedule"
        case .shortcuts: return "Shortcuts"
        case .popover: return "Popover"
        case .menubar: return "Menubar"
        case .other: return "Other"
        case .settings: return "Settings"
        case .help: return "Help"
        }
    }

    /// SF Symbol name.
    public var symbol: String {
        switch self {
        case .dashboard: return "square.grid.2x2"
        case .chargeControl: return "battery.100percent.bolt"
        case .sleepBehavior: return "moon"
        case .energyUse: return "leaf"
        case .schedule: return "calendar.badge.clock"
        case .shortcuts: return "square.2.layers.3d"
        case .popover: return "bubble.middle.top"
        case .menubar: return "menubar.arrow.up.rectangle"
        case .other: return "shippingbox"
        case .settings: return "gearshape"
        case .help: return "questionmark.circle"
        }
    }

    public var section: String? {
        switch self {
        case .dashboard: return nil
        case .chargeControl, .sleepBehavior, .energyUse: return "Battery Care"
        case .schedule, .shortcuts: return "Automations"
        case .popover, .menubar, .other: return "Appearance"
        case .settings, .help: return nil
        }
    }
}

public enum HelperConnection: Equatable, Sendable {
    case unknown
    case notInstalled
    case connected
    /// Helper running but its version differs from the app's bundled helper.
    case outdated(installed: String)
    case error(String)

    public var isConnected: Bool {
        switch self {
        case .connected, .outdated: return true
        default: return false
        }
    }
}

@MainActor
@Observable
public final class AppModel {
    /// The live model used by the app. Previews/snapshots create their own via `preview(...)`.
    public static let shared = AppModel(preview: false)

    // MARK: Live data
    public var battery: BatterySnapshot = BatterySnapshot()
    public var helperStatus: HelperStatus?
    public var helperConnection: HelperConnection = .unknown
    /// Local, editable mirror of the helper's ChargeConfig. Edit via `updateConfig`.
    public var config: ChargeConfig = ChargeConfig()
    public var history: [HistorySample] = []
    public var energyApps: [EnergyApp] = []
    public var energyAppsLoading: Bool = false
    /// Hardware capabilities (from the helper when connected, else detected locally read-only).
    public var capabilities: HardwareCapabilities = HardwareCapabilities()
    /// Last user-visible error (shown as a banner); nil when none.
    public var lastError: String?
    /// True while install/uninstall of the helper is in progress.
    public var helperOperationInProgress: Bool = false
    /// Another battery tool (AlDente) helper detected on this Mac.
    public var conflictingToolDetected: Bool = false

    // Additions after 1.0 (internal; the public surface above is unchanged).
    /// `lastError` is an expected refusal ("already at the limit") rather than a failure.
    var lastErrorIsRefusal: Bool = false
    /// AlDente (its app or its root helper) is running right now — not just installed.
    var conflictingToolRunning: Bool = false
    /// Modification date of the detected AlDente helper plist (keys the dismissal).
    var conflictPlistDate: Date?
    /// When "Re-apply" last worked, for the few seconds its buttons say so.
    var reapplyConfirmedAt: Date?
    /// What macOS allows for ChargeGuard's notifications.
    var notificationAuthorization: NotificationAuthorization = .unknown
    /// Daily battery-health log written by the helper (health.csv), oldest first.
    var healthHistory: [HealthLogEntry] = []
    /// Sensor readings and busiest apps, sampled while the popover is open (AppModel+Live).
    var live: LivePower?
    /// Parts of `live` that change rarely, kept apart so that views showing only these are not
    /// re-evaluated with every reading.
    var liveTemperature: Double?
    var liveFlow: BatteryFlow?
    var appUsage: [AppUsage] = []

    // MARK: UI state
    public var selectedPage: SidebarPage = .dashboard
    public var showOnboarding: Bool = false
    public let isPreview: Bool

    /// App-only preferences, persisted to UserDefaults on change.
    public var prefs: AppPreferences = AppPreferences() {
        didSet { if prefs != oldValue { prefsDidChange(from: oldValue) } }
    }

    /// Set by the app delegate: opens/focuses the main window at a page.
    @ObservationIgnored public var openWindowHandler: ((SidebarPage?) -> Void)?
    /// Set by the app delegate: called when menu-bar relevant data/prefs change.
    @ObservationIgnored public var statusItemNeedsUpdate: (() -> Void)?

    public init(preview: Bool) {
        self.isPreview = preview
        if !preview { loadPrefs() }
    }

    /// A fully populated model for previews and UI snapshots. No I/O.
    public static func preview(mode: ControlMode = .limitReached, percent: Int = 80, limit: Int = 80,
                               plugged: Bool = true, helper: HelperConnection = .connected) -> AppModel {
        let m = AppModel(preview: true)
        m.battery = BatterySnapshot.preview(percent: percent, charging: mode == .charging || mode == .topUp, plugged: plugged)
        var status = HelperStatus.preview(mode: mode, limit: limit)
        status.reading = m.battery.reading
        m.helperStatus = helper.isConnected ? status : nil
        m.helperConnection = helper
        m.config = status.config
        m.capabilities = status.capabilities
        let now = Date()
        m.history = (0..<288).map { i in
            let t = now.addingTimeInterval(Double(i - 288) * 300)
            let p = 55 + Int(25 * sin(Double(i) / 30))
            return HistorySample(time: t, percent: p, hardwarePercent: Double(p) - 2, temperatureC: 29 + 3 * sin(Double(i) / 17),
                                 batteryPowerW: 12 * cos(Double(i) / 30), systemPowerW: 9 + 3 * sin(Double(i) / 11),
                                 pluggedIn: i % 100 > 30, mode: .charging)
        }
        m.energyApps = [
            EnergyApp(pid: 101, name: "Xcode", energyImpact: 48.2, bundlePath: "/Applications/Xcode.app"),
            EnergyApp(pid: 102, name: "Safari", energyImpact: 21.7, bundlePath: "/Applications/Safari.app"),
            EnergyApp(pid: 103, name: "Music", energyImpact: 12.4, bundlePath: "/System/Applications/Music.app"),
        ]
        m.appUsage = [
            AppUsage(id: "WindowServer", name: "WindowServer", cpuPercent: 21.9, gpuPercent: 9.4, bundlePath: nil),
            AppUsage(id: "Safari", name: "Safari", cpuPercent: 12.4, gpuPercent: 3.1, bundlePath: "/Applications/Safari.app"),
            AppUsage(id: "Xcode", name: "Xcode", cpuPercent: 7.1, bundlePath: "/Applications/Xcode.app"),
            AppUsage(id: "Music", name: "Music", cpuPercent: 2.8, bundlePath: "/System/Applications/Music.app"),
            AppUsage(id: "bluetoothd", name: "bluetoothd", cpuPercent: 0.5, bundlePath: nil),
        ]
        m.config.schedules = [
            ScheduleEntry(weekdays: [2, 3, 4, 5, 6], hour: 7, minute: 30, action: .topUp, value: 0, name: "Before work"),
            ScheduleEntry(weekdays: [1, 7], hour: 22, minute: 0, action: .setLimit, value: 60, name: "Weekend storage"),
        ]
        m.healthHistory = (0..<10).map { i in
            HealthLogEntry(date: now.addingTimeInterval(Double(i - 9) * 30 * 86_400), cycleCount: 120 + i * 9,
                           maxCapacitymAh: 6_300 - i * 12, designCapacitymAh: 6_249,
                           healthPercent: 100.8 - Double(i) * 0.35)
        }
        m.prefs.onboardingCompleted = true
        return m
    }

    // MARK: Derived values

    /// Percentage shown in the UI (respects showHardwarePercentage).
    public var displayPercent: Int {
        prefs.showHardwarePercentage ? Int(battery.hardwarePercent.rounded()) : battery.percent
    }

    public var mode: ControlMode {
        if let s = helperStatus { return s.mode }
        if !battery.externalConnected { return .onBattery }
        // Plugged in but not charging without our helper: macOS (or another tool) is holding
        // the charge, so ChargeGuard is not in control — not "On battery".
        return battery.isCharging ? .charging : (battery.fullyCharged ? .full : .disabled)
    }

    public var statusMessage: String {
        if let s = helperStatus { return s.statusMessage }
        switch helperConnection {
        case .notInstalled: return "Helper not installed — charge limit inactive"
        case .error(let e): return e
        default: return mode.title
        }
    }

    public var isHelperReady: Bool { helperConnection.isConnected }

    // MARK: Lifecycle

    /// Start polling the battery + helper (no-op in preview).
    public func start() {
        guard !isPreview else { return }
        startImpl()
    }

    /// Refresh battery snapshot + helper status now.
    public func refresh() async {
        guard !isPreview else { return }
        await refreshImpl()
    }

    // MARK: Config / commands

    /// Mutates the local config immediately (UI stays responsive) and pushes it to the
    /// helper (debounced ~300 ms). Values are validated before sending.
    public func updateConfig(_ mutate: (inout ChargeConfig) -> Void) {
        var c = config
        mutate(&c)
        c = c.validated()
        guard c != config else { return }
        let old = config
        config = c
        guard !isPreview else { return }
        configEdited(from: old)
    }

    public func setChargeLimit(_ value: Int) {
        updateConfig { $0.chargeLimit = value }
    }

    /// Sends a command (top up, discharge, calibration, pause, enable/disable...).
    public func perform(_ command: HelperCommand, value: Int? = nil) {
        guard !isPreview else { return }
        performImpl(command, value: value)
    }

    public func loadHistory(hours: Int) async {
        guard !isPreview else { return }
        await loadHistoryImpl(hours: hours)
    }

    public func refreshEnergyApps() async {
        guard !isPreview else { return }
        await refreshEnergyAppsImpl()
    }

    // MARK: Helper install / maintenance

    /// Runs the bundled install script with administrator privileges (macOS password prompt).
    @discardableResult
    public func installHelper() async -> Bool {
        guard !isPreview else { return true }
        return await installHelperImpl()
    }

    /// Restores macOS default charging and removes the helper (password prompt).
    @discardableResult
    public func uninstallHelper() async -> Bool {
        guard !isPreview else { return true }
        return await uninstallHelperImpl()
    }

    /// Writes a debug report (status, config, battery raw properties, capabilities, recent
    /// helper log) to a user-chosen location via NSSavePanel.
    public func saveDebugFile() {
        guard !isPreview else { return }
        saveDebugFileImpl()
    }

    /// Resets app preferences and the helper config to defaults.
    public func resetSettings() {
        guard !isPreview else { return }
        resetSettingsImpl()
    }

    public func openMainWindow(_ page: SidebarPage? = nil) {
        if let page { selectedPage = page }
        if let openWindowHandler {
            openWindowHandler(page)
        } else if !isPreview {
            // Not set up yet (e.g. a Shortcuts action launched the app): the app delegate
            // opens the window once launch has finished.
            runtime.pendingWindowRequest = true
        }
    }
}
