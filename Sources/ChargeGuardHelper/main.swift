import Foundation
import HelperKit

// chargeguard-helper — root LaunchDaemon (com.chargeguard.helper) that enforces the
// charge limit. Started by launchd with `--daemon`; for testing as a normal user:
//   CHARGEGUARD_SOCKET=… CHARGEGUARD_SUPPORT_DIR=… CHARGEGUARD_LOG_DIR=… \
//     chargeguard-helper --dry-run --verbose --run-seconds 20

let usage = """
usage: chargeguard-helper [--daemon] [--dry-run] [--verbose] [--run-seconds N] [--version]

  --daemon          run as the LaunchDaemon (default behaviour)
  --dry-run         read real battery/SMC values and log intended changes without writing
  --verbose, -v     log every evaluation
  --run-seconds N   exit (restoring macOS defaults) after N seconds
  --version         print the version and exit
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("chargeguard-helper: \(message)\n\n\(usage)\n".utf8))
    exit(64)   // EX_USAGE
}

var options = HelperOptions()
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
    switch argument {
    case "--daemon":
        break
    case "--dry-run":
        options.dryRun = true
    case "--verbose", "-v":
        options.verbose = true
    case "--run-seconds":
        guard let text = arguments.next(), let seconds = Double(text), seconds.isFinite, seconds >= 0 else {
            fail("--run-seconds needs a non-negative number")
        }
        options.runSeconds = seconds
    case "--version":
        print("chargeguard-helper \(HelperDaemon.version)")
        exit(0)
    case "--help", "-h":
        print(usage)
        exit(0)
    default:
        fail("unknown argument '\(argument)'")
    }
}
exit(HelperDaemon(options: options).run())
