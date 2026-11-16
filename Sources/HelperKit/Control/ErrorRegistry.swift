import Foundation

/// Current problems by subsystem. `HelperStatus.lastError` is the combined summary, and a
/// subsystem's entry clears as soon as it works again.
struct ErrorRegistry {
    enum Source: Int, CaseIterable, Comparable {
        /// `conflict`: another program changed the charging/adapter keys recently.
        /// `progress`: a discharge or calibration was ended automatically (e.g. the battery
        /// level stopped moving); shown for a while so the user learns why it stopped.
        /// `sleep`: sleep/wake notifications are unavailable.
        /// `macOSLimit`: Bypass wants macOS's Charge Limit set, and macOS does not enforce it.
        case hardware, conflict, progress, sleep, powerAssertion, lowPowerMode, macOSLimit, persistence, history, healthLog

        static func < (lhs: Source, rhs: Source) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private var messages: [Source: String] = [:]

    /// Sets (or clears, with nil) the message for `source`. Returns true when it changed.
    @discardableResult
    mutating func set(_ source: Source, _ message: String?) -> Bool {
        guard messages[source] != message else { return false }
        messages[source] = message
        return true
    }

    func message(for source: Source) -> String? { messages[source] }

    var summary: String? {
        let parts = messages.keys.sorted().compactMap { messages[$0] }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }
}
