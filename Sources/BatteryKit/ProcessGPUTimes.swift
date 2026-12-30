import Foundation
import IOKit

/// The GPU time every process has used so far, from the I/O registry (about 0.2 ms a read).
///
/// The Apple GPU driver has one user-client entry per process and device it opened, with the
/// process in `IOUserClientCreator` ("pid 419, WindowServer") and, per command queue, the
/// nanoseconds of GPU work in `AppUsage`. An entry disappears with its client, so readings are
/// compared entry by entry rather than summed per process first.
struct ProcessGPUTimes {
    struct Entry: Equatable {
        var pid: Int32
        var seconds: Double
    }

    /// Which process a client belongs to never changes, so it is asked once.
    private var creators: [UInt64: Int32] = [:]

    /// Keyed by registry entry ID. nil when the Mac's GPU driver does not report usage.
    mutating func read() -> [UInt64: Entry]? {
        let accelerator = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"))
        guard accelerator != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(accelerator) }
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(children) }

        var entries: [UInt64: Entry] = [:]
        var stillThere: [UInt64: Int32] = [:]
        while case let client = IOIteratorNext(children), client != IO_OBJECT_NULL {
            defer { IOObjectRelease(client) }
            // Most clients never submitted work: skip them before asking for anything else.
            guard let usage = Self.property(Self.usageKey, of: client), CFGetTypeID(usage) == CFArrayGetTypeID(),
                  let seconds = Self.seconds(fromUsage: unsafeDowncast(usage, to: CFArray.self)) else { continue }
            var id: UInt64 = 0
            guard IORegistryEntryGetRegistryEntryID(client, &id) == KERN_SUCCESS,
                  let pid = creators[id] ?? (Self.property(Self.creatorKey, of: client) as? String)
                    .flatMap(Self.pid(fromCreator:)) else { continue }
            stillThere[id] = pid
            entries[id] = Entry(pid: pid, seconds: seconds)
        }
        creators = stillThere
        return entries
    }

    /// GPU seconds used per process between two readings; idle processes are left out.
    static func used(from old: [UInt64: Entry], to new: [UInt64: Entry]) -> [Int32: Double] {
        var used: [Int32: Double] = [:]
        for (id, entry) in new {
            // A closed command queue takes its share of the total with it: no work, not negative.
            let delta = entry.seconds - (old[id]?.seconds ?? 0)
            if delta > 0 { used[entry.pid, default: 0] += delta }
        }
        return used
    }

    /// "pid 419, WindowServer" → 419.
    static func pid(fromCreator creator: String) -> Int32? {
        guard creator.hasPrefix("pid ") else { return nil }
        return Int32(creator.dropFirst(4).prefix { $0.isNumber })
    }

    /// The sum over a client's command queues; nil when it has none. Reads the Core Foundation
    /// objects directly: bridging every dictionary to Swift took most of the time.
    static func seconds(fromUsage usage: CFArray) -> Double? {
        let count = CFArrayGetCount(usage)
        guard count > 0 else { return nil }
        var nanoseconds: Int64 = 0
        for index in 0..<count {
            guard let item = CFArrayGetValueAtIndex(usage, index) else { continue }
            let queue = Unmanaged<CFTypeRef>.fromOpaque(item).takeUnretainedValue()
            guard CFGetTypeID(queue) == CFDictionaryGetTypeID(),
                  let raw = CFDictionaryGetValue(unsafeDowncast(queue, to: CFDictionary.self),
                                                 Unmanaged.passUnretained(timeKey).toOpaque()) else { continue }
            let number = Unmanaged<CFTypeRef>.fromOpaque(raw).takeUnretainedValue()
            guard CFGetTypeID(number) == CFNumberGetTypeID() else { continue }
            var value: Int64 = 0
            CFNumberGetValue(unsafeDowncast(number, to: CFNumber.self), .sInt64Type, &value)
            nanoseconds += max(0, value)
        }
        return Double(nanoseconds) / 1_000_000_000
    }

    private static let usageKey = "AppUsage" as CFString
    private static let creatorKey = "IOUserClientCreator" as CFString
    private static let timeKey = "accumulatedGPUTime" as CFString

    private static func property(_ name: CFString, of entry: io_registry_entry_t) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(entry, name, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }
}
