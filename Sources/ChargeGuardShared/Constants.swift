import Foundation

/// Global constants shared by the app, the root helper daemon and the CLI.
public enum CGConstants {
    public static let appName = "ChargeGuard"
    public static let appVersion = "1.4.0"
    public static let appBundleID = "com.chargeguard.app"
    public static let helperLabel = "com.chargeguard.helper"
    public static let cliBundleID = "com.chargeguard.cli"

    /// Version of the helper daemon binary. The app compares this with the running helper
    /// and offers to update the helper when they differ.
    public static let helperVersion = "1.4.0"
    /// Bump when the IPC wire format changes incompatibly.
    public static let protocolVersion = 1

    public static let urlScheme = "chargeguard"

    // MARK: Installed locations (root-owned)
    public static let helperInstallPath = "/Library/PrivilegedHelperTools/com.chargeguard.helper"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.chargeguard.helper.plist"
    public static let cliInstallPath = "/usr/local/bin/chargeguard"
    public static let defaultSupportDirectory = "/Library/Application Support/ChargeGuard"
    public static let defaultLogDirectory = "/Library/Logs/ChargeGuard"
    public static let defaultSocketPath = "/var/run/com.chargeguard.helper.sock"

    // MARK: Known conflicting software
    public static let alDenteHelperPlist = "/Library/LaunchDaemons/com.apphousekitchen.aldente-pro.helper.plist"
    public static let alDenteHelperPlistFree = "/Library/LaunchDaemons/com.apphousekitchen.aldente.helper.plist"

    // MARK: Safety limits
    /// Charge limit can never be set lower than this.
    public static let minimumChargeLimit = 20
    public static let maximumChargeLimit = 100
    /// Forced discharge never goes below this percentage, whatever the configuration says.
    public static let dischargeFloorPercent = 10
    /// Calibration discharges down to this level.
    public static let calibrationLowPercent = 10
    /// Calibration holds at 100% for this long.
    public static let calibrationHoldSeconds: TimeInterval = 60 * 60

    // MARK: Overridable paths (env vars let tests / dry-run use temp locations)

    /// Socket path. Override with `CHARGEGUARD_SOCKET`.
    public static var socketPath: String {
        ProcessInfo.processInfo.environment["CHARGEGUARD_SOCKET"] ?? defaultSocketPath
    }

    /// Support directory holding config.json, state.json, history.csv.
    /// Override with `CHARGEGUARD_SUPPORT_DIR`.
    public static var supportDirectory: String {
        ProcessInfo.processInfo.environment["CHARGEGUARD_SUPPORT_DIR"] ?? defaultSupportDirectory
    }

    public static var logDirectory: String {
        ProcessInfo.processInfo.environment["CHARGEGUARD_LOG_DIR"] ?? defaultLogDirectory
    }

    public static var configPath: String { supportDirectory + "/config.json" }
    public static var statePath: String { supportDirectory + "/state.json" }
    public static var historyPath: String { supportDirectory + "/history.csv" }
    public static var healthLogPath: String { supportDirectory + "/health.csv" }
    public static var helperLogPath: String { logDirectory + "/helper.log" }
}
