import Foundation
import IOKit
import IOKit.pwr_mgt

/// Whether the Mac is fully awake or in a *dark wake* (maintenance / Power Nap wake: CPU
/// and network only, display off, usually with the lid closed). `kIOMessageSystemHasPoweredOn`
/// is delivered for both, so the helper asks this before resuming a forced discharge.
protocol SystemPowerStateReading: AnyObject {
    /// True in a full wake, false in a dark wake, nil when unknown.
    func isFullWake() -> Bool?
}

/// Reads the "System Capabilities" property of `IOPMrootDomain`, which the kernel updates
/// on every power transition. `kIOPMSystemCapabilityGraphics` (0x02, IOPM.h) is clear during
/// dark wakes and set in a full wake (e.g. 0x0F = CPU | graphics | audio | network).
final class RootDomainPowerState: SystemPowerStateReading {
    static let capabilitiesKey = "System Capabilities"
    /// `kIOPMSystemCapabilityGraphics`.
    static let graphicsCapability: UInt64 = 0x02

    private let rootDomain: io_registry_entry_t

    init() {
        rootDomain = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    }

    deinit {
        if rootDomain != 0 { IOObjectRelease(rootDomain) }
    }

    func isFullWake() -> Bool? {
        guard rootDomain != 0,
              let property = IORegistryEntryCreateCFProperty(rootDomain, Self.capabilitiesKey as CFString,
                                                             kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let capabilities = property as? NSNumber else { return nil }
        return Self.isFullWake(capabilities: capabilities.uint64Value)
    }

    static func isFullWake(capabilities: UInt64) -> Bool { capabilities & graphicsCapability != 0 }
}
