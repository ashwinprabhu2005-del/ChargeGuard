import Foundation
import ChargeGuardShared

// CONTRACT FILE — app-only preferences (stored in UserDefaults as JSON under "prefs.v1").
// Fields may be added (with defaults + decodeIfPresent); do not rename/remove existing ones.

public enum MenuBarIconStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case batteryWithPercent   // battery glyph + "78%"
    case batteryOnly          // battery glyph only
    case percentOnly          // "78%" text only
    case appIcon              // ChargeGuard glyph (bolt shield)
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .batteryWithPercent: return "Battery + Percentage"
        case .batteryOnly: return "Battery Icon"
        case .percentOnly: return "Percentage Only"
        case .appIcon: return "App Icon"
        }
    }
}

public enum AppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, light, dark
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

/// Energy Impact threshold for "Apps Using Significant Energy".
public enum EnergyThreshold: String, Codable, CaseIterable, Identifiable, Sendable {
    case low, medium, high
    public var id: String { rawValue }
    public var value: Double {
        switch self {
        case .low: return 2
        case .medium: return 10
        case .high: return 30
        }
    }
    public var title: String {
        switch self {
        case .low: return "Low Usage (>2)"
        case .medium: return "Medium Usage (>10)"
        case .high: return "High Usage (>30)"
        }
    }
}

/// Which columns the popover's app list shows (and measures).
public enum AppUsageColumns: String, Codable, CaseIterable, Identifiable, Sendable {
    case cpu, gpu, both
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .both: return "Both"
        }
    }
    public var showsCPU: Bool { self != .gpu }
    public var showsGPU: Bool { self != .cpu }
}

public struct AppPreferences: Codable, Equatable, Sendable {
    // MARK: Menu bar
    public var menuBarStyle: MenuBarIconStyle = .batteryWithPercent
    public var menuBarShowStatusGlyph: Bool = true      // bolt / pause / minus overlay
    public var menuBarShowPower: Bool = false            // "+25W" / "-5W"
    public var menuBarShowTemperature: Bool = false      // "31°"
    public var menuBarShowTimeRemaining: Bool = false    // "4:12"
    public var menuBarColorful: Bool = false             // tinted icon (green/orange/blue) vs monochrome
    public var menuBarUseHardwarePercent: Bool = false

    // MARK: Popover
    public var popoverShowSlider: Bool = true
    public var popoverShowDischargeButton: Bool = true
    public var popoverShowTopUpButton: Bool = true
    public var popoverShowStatusLine: Bool = true        // mode + message
    public var popoverShowBatteryDetails: Bool = true    // % / time remaining / power
    public var popoverShowHealth: Bool = false
    public var popoverShowTemperature: Bool = true
    public var popoverShowApps: Bool = true              // busiest apps
    public var popoverAppColumns: AppUsageColumns = .both
    public var popoverShowAdapter: Bool = false
    public var popoverShowPresets: Bool = true
    public var popoverShowSailingHeatToggles: Bool = false
    public var limitPresets: [Int] = [50, 60, 70, 80, 90, 100]

    // MARK: Other / appearance
    public var showDockIcon: Bool = true
    public var reduceTransparency: Bool = false
    public var appearance: AppearanceMode = .system
    public var showHardwarePercentage: Bool = false
    public var launchAtLogin: Bool = false

    // MARK: Notifications
    public var notifyLimitReached: Bool = true
    public var notifyHeatProtection: Bool = true
    public var notifyCalibration: Bool = true
    public var notifyTopUpFinished: Bool = true
    public var notifyDischargeFinished: Bool = true
    public var notifyHelperProblems: Bool = true

    // MARK: Energy / refresh
    public var energyThreshold: EnergyThreshold = .medium
    /// Keep refreshing battery data (menu bar) while no window/popover is open.
    public var backgroundUpdates: Bool = true
    public var refreshIntervalSeconds: Double = 10

    // MARK: Onboarding
    public var onboardingCompleted: Bool = false

    // MARK: Notices
    /// Modification date (seconds since 1970) of the other charge manager's helper plist
    /// for which the "installed but not running" note was dismissed.
    public var dismissedConflictNoteForPlistDate: Double? = nil

    public init() {}

    enum CodingKeys: String, CodingKey {
        case menuBarStyle, menuBarShowStatusGlyph, menuBarShowPower, menuBarShowTemperature, menuBarShowTimeRemaining
        case menuBarColorful, menuBarUseHardwarePercent
        case popoverShowSlider, popoverShowDischargeButton, popoverShowTopUpButton, popoverShowStatusLine
        case popoverShowBatteryDetails, popoverShowHealth, popoverShowTemperature, popoverShowAdapter, popoverShowApps, popoverAppColumns
        case popoverShowPresets, popoverShowSailingHeatToggles, limitPresets
        case showDockIcon, reduceTransparency, appearance, showHardwarePercentage, launchAtLogin
        case notifyLimitReached, notifyHeatProtection, notifyCalibration, notifyTopUpFinished
        case notifyDischargeFinished, notifyHelperProblems
        case energyThreshold, backgroundUpdates, refreshIntervalSeconds, onboardingCompleted
        case dismissedConflictNoteForPlistDate
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences()
        func v<T: Decodable>(_ k: CodingKeys, _ def: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? def }
        menuBarStyle = v(.menuBarStyle, d.menuBarStyle)
        menuBarShowStatusGlyph = v(.menuBarShowStatusGlyph, d.menuBarShowStatusGlyph)
        menuBarShowPower = v(.menuBarShowPower, d.menuBarShowPower)
        menuBarShowTemperature = v(.menuBarShowTemperature, d.menuBarShowTemperature)
        menuBarShowTimeRemaining = v(.menuBarShowTimeRemaining, d.menuBarShowTimeRemaining)
        menuBarColorful = v(.menuBarColorful, d.menuBarColorful)
        menuBarUseHardwarePercent = v(.menuBarUseHardwarePercent, d.menuBarUseHardwarePercent)
        popoverShowSlider = v(.popoverShowSlider, d.popoverShowSlider)
        popoverShowDischargeButton = v(.popoverShowDischargeButton, d.popoverShowDischargeButton)
        popoverShowTopUpButton = v(.popoverShowTopUpButton, d.popoverShowTopUpButton)
        popoverShowStatusLine = v(.popoverShowStatusLine, d.popoverShowStatusLine)
        popoverShowBatteryDetails = v(.popoverShowBatteryDetails, d.popoverShowBatteryDetails)
        popoverShowHealth = v(.popoverShowHealth, d.popoverShowHealth)
        popoverShowTemperature = v(.popoverShowTemperature, d.popoverShowTemperature)
        popoverShowAdapter = v(.popoverShowAdapter, d.popoverShowAdapter)
        popoverShowApps = v(.popoverShowApps, d.popoverShowApps)
        popoverAppColumns = v(.popoverAppColumns, d.popoverAppColumns)
        popoverShowPresets = v(.popoverShowPresets, d.popoverShowPresets)
        popoverShowSailingHeatToggles = v(.popoverShowSailingHeatToggles, d.popoverShowSailingHeatToggles)
        limitPresets = v(.limitPresets, d.limitPresets)
        showDockIcon = v(.showDockIcon, d.showDockIcon)
        reduceTransparency = v(.reduceTransparency, d.reduceTransparency)
        appearance = v(.appearance, d.appearance)
        showHardwarePercentage = v(.showHardwarePercentage, d.showHardwarePercentage)
        launchAtLogin = v(.launchAtLogin, d.launchAtLogin)
        notifyLimitReached = v(.notifyLimitReached, d.notifyLimitReached)
        notifyHeatProtection = v(.notifyHeatProtection, d.notifyHeatProtection)
        notifyCalibration = v(.notifyCalibration, d.notifyCalibration)
        notifyTopUpFinished = v(.notifyTopUpFinished, d.notifyTopUpFinished)
        notifyDischargeFinished = v(.notifyDischargeFinished, d.notifyDischargeFinished)
        notifyHelperProblems = v(.notifyHelperProblems, d.notifyHelperProblems)
        energyThreshold = v(.energyThreshold, d.energyThreshold)
        backgroundUpdates = v(.backgroundUpdates, d.backgroundUpdates)
        refreshIntervalSeconds = v(.refreshIntervalSeconds, d.refreshIntervalSeconds)
        onboardingCompleted = v(.onboardingCompleted, d.onboardingCompleted)
        dismissedConflictNoteForPlistDate = v(.dismissedConflictNoteForPlistDate, d.dismissedConflictNoteForPlistDate)
    }
}
