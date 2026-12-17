import Foundation
import ChargeGuardShared

/// File-system locations used by the helper. Injected so tests and `--dry-run` sessions can
/// point everything into a temporary directory.
struct HelperPaths: Equatable, Sendable {
    var supportDirectory: String
    var logDirectory: String
    var socketPath: String

    init(supportDirectory: String, logDirectory: String, socketPath: String) {
        self.supportDirectory = supportDirectory
        self.logDirectory = logDirectory
        self.socketPath = socketPath
    }

    /// Locations from `CGConstants`, honouring the `CHARGEGUARD_SOCKET`,
    /// `CHARGEGUARD_SUPPORT_DIR` and `CHARGEGUARD_LOG_DIR` environment overrides.
    static func fromEnvironment() -> HelperPaths {
        HelperPaths(supportDirectory: CGConstants.supportDirectory,
                    logDirectory: CGConstants.logDirectory,
                    socketPath: CGConstants.socketPath)
    }

    var configPath: String { supportDirectory + "/config.json" }
    var statePath: String { supportDirectory + "/state.json" }
    var historyPath: String { supportDirectory + "/history.csv" }
    var healthLogPath: String { supportDirectory + "/health.csv" }
    /// The user's own Low Power Mode settings from before the helper changed them.
    var lowPowerBaselinePath: String { supportDirectory + "/lowpowermode-baseline.json" }
    /// What ChargeGuard changed in macOS's stored Charge Limit (to put it back).
    var macOSLimitMemoryPath: String { supportDirectory + "/macos-limit.json" }
    var gaugeCheckMemoryPath: String { supportDirectory + "/full-charge-setting.json" }
    /// launchd sends the helper's stdout/stderr here (see the LaunchDaemon plist).
    var helperLogPath: String { logDirectory + "/helper.log" }
}
