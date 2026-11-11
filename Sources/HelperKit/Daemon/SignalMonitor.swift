import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Delivers termination signals as dispatch events so the helper can restore macOS
/// defaults before exiting. The signals stay ignored at the process level after `stop()`:
/// a second SIGTERM during shutdown must not kill the process half-way through restoring.
final class SignalMonitor {
    static let terminationSignals: [Int32] = [SIGTERM, SIGINT, SIGHUP]

    private var sources: [DispatchSourceSignal] = []

    init() {}

    func start(_ signals: [Int32] = SignalMonitor.terminationSignals, queue: DispatchQueue,
               handler: @escaping (Int32) -> Void) {
        for number in signals {
            // Without SIG_IGN the default action would terminate the process before the
            // dispatch source runs.
            Darwin.signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler { handler(number) }
            source.resume()
            sources.append(source)
        }
    }

    func stop() {
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }

    static func name(of number: Int32) -> String {
        switch number {
        case SIGTERM: return "SIGTERM"
        case SIGINT: return "SIGINT"
        case SIGHUP: return "SIGHUP"
        default: return "signal \(number)"
        }
    }
}
