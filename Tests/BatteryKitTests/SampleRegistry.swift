import Foundation
import XCTest

/// Loads docs/ioreg-AppleSmartBattery-sample.plist (an `ioreg -a` dump of the target M5 Mac,
/// taken on battery at 73 %).
enum SampleRegistry {
    static var url: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // BatteryKitTests
            .deletingLastPathComponent()   // Tests
            .deletingLastPathComponent()   // repo root
            .appendingPathComponent("docs/ioreg-AppleSmartBattery-sample.plist")
    }

    static func load() throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, format: nil)
        // `ioreg -a` wraps the matching entries in an array.
        if let entries = plist as? [[String: Any]], let first = entries.first { return first }
        if let dict = plist as? [String: Any] { return dict }
        throw XCTSkip("Unexpected sample plist layout")
    }
}
