import Foundation
import notify

/// Whether macOS is charging the battery to 100% whatever the Charge Limit says.
///
/// powerd does this now and then to recalibrate the battery gauge ("Charge To Full Request" in
/// its log): it posts this Darwin notification with a non-zero state, suspends the Charge Limit
/// ("SOC limit policy suspend due to mitigation active") and puts the limit back afterwards.
/// Observed on macOS 27.2.1 right after another adapter was plugged in, with the last full
/// charge two weeks back. The state is readable without privileges.
enum ChargeToFullOverride {
    static let notification = "com.apple.system.powersources.chargingtofulloverride"

    /// nil when the state can't be read.
    static func isActive(name: String = notification) -> Bool? {
        var token: Int32 = 0
        guard notify_register_check(name, &token) == NOTIFY_STATUS_OK else { return nil }
        defer { notify_cancel(token) }
        var state: UInt64 = 0
        guard notify_get_state(token, &state) == NOTIFY_STATUS_OK else { return nil }
        return state != 0
    }
}
