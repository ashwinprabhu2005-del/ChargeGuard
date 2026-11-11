import Foundation

/// Source of "now" for the control loop. Injected so tests can drive time explicitly.
protocol HelperClock: AnyObject {
    var now: Date { get }
}

/// Wall-clock time.
final class SystemClock: HelperClock {
    init() {}
    var now: Date { Date() }
}
