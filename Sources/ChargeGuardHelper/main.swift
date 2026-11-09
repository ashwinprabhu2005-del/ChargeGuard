import Foundation
import HelperKit

// Usage: chargeguard-helper [--daemon] [--dry-run] [--verbose] [--run-seconds N]
var options = HelperOptions()
var args = CommandLine.arguments.dropFirst().makeIterator()
while let a = args.next() {
    switch a {
    case "--dry-run": options.dryRun = true
    case "--verbose", "-v": options.verbose = true
    case "--run-seconds": options.runSeconds = Double(args.next() ?? "0") ?? 0
    case "--daemon": break
    case "--version": print("chargeguard-helper 1.0.0"); exit(0)
    default: break
    }
}
exit(HelperDaemon(options: options).run())
