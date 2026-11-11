import Foundation
import ChargeGuardShared

public extension HelperDaemon {
    /// Helper version reported by `--version` and in `HelperStatus.helperVersion`.
    static var version: String { CGConstants.helperVersion }
}
