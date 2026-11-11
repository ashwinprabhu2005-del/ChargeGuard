import Foundation
import IOKit
import IOKit.ps

/// Reads the AppleSmartBattery IORegistry entry (the battery gauge driver).
enum AppleSmartBatteryRegistry {
    static let serviceName = "AppleSmartBattery"

    /// All properties of the AppleSmartBattery service, or nil when the Mac has no battery
    /// (desktops) or the registry cannot be read.
    static func copyProperties() -> [String: Any]? {
        // IOServiceGetMatchingService consumes the matching dictionary reference.
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(serviceName))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }

        var properties: Unmanaged<CFMutableDictionary>?
        let kr = IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0)
        guard kr == KERN_SUCCESS, let dict = properties?.takeRetainedValue() else { return nil }
        return dict as NSDictionary as? [String: Any]
    }
}

/// What powerd reports through IOPowerSources (the same data that drives the menu bar
/// battery item): the internal battery description, the providing source and adapter details.
struct PowerSourcesInfo {
    /// `IOPSGetPowerSourceDescription` of the internal battery ("Time to Empty",
    /// "BatteryHealth", "LPM Active", …).
    var internalBattery: [String: Any]?
    /// "AC Power", "Battery Power" or "UPS Power".
    var providingSourceType: String?
    /// `IOPSCopyExternalPowerAdapterDetails` (nil when no adapter is attached).
    var adapterDetails: [String: Any]?

    static let empty = PowerSourcesInfo()

    static func read() -> PowerSourcesInfo {
        var result = PowerSourcesInfo()
        result.adapterDetails = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as NSDictionary? as? [String: Any]

        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return result }
        result.providingSourceType = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?

        guard let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return result }
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue()
                    as NSDictionary? as? [String: Any] else { continue }
            if description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType {
                result.internalBattery = description
                break
            }
        }
        return result
    }
}
