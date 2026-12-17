import Foundation
import IOKit

/// System-level power facts that are not part of the battery gauge: whether the lid is
/// closed, macOS's own charge limit, and whether macOS is overriding it to charge to full.
struct SystemPowerState: Equatable, Sendable {
    /// `AppleClamshellState` (nil = unknown, e.g. a desktop Mac).
    var lidClosed: Bool?
    /// macOS 26.4+ Charge Limit in percent, 100 = none (nil = unknown / not available).
    var chargeLimit: Int?
    /// See `ChargeToFullOverride` (nil = unknown).
    var chargingToFull: Bool?

    static let unknown = SystemPowerState()

    /// Reads the values. Never blocks on a subprocess (see `SystemChargeLimitMonitor`).
    static func read() -> SystemPowerState {
        SystemPowerState(lidClosed: Clamshell.isClosed(), chargeLimit: SystemChargeLimitMonitor.shared.currentLimit(),
                         chargingToFull: ChargeToFullOverride.isActive())
    }
}

/// The lid (clamshell) state from the root power domain. Readable without privileges.
///
/// Why it matters: cutting the adapter input makes macOS treat the Mac as running on
/// battery, and a Mac in clamshell mode (lid closed, external display) then goes to sleep.
/// The controller therefore pauses forced discharge while the lid is closed.
enum Clamshell {
    static func isClosed() -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard let value = IORegistryEntryCreateCFProperty(service, "AppleClamshellState" as CFString,
                                                          kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        return RegistryValue.bool(value)
    }
}
