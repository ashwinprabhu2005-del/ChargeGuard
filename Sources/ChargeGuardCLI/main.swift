import Foundation

// `chargeguard` — command-line front end for ChargeGuard.
//
// Read-only commands (battery, smc, version, help) work without the helper. Everything that
// changes charging behaviour is forwarded to the root helper over its Unix socket; the CLI
// itself never writes SMC keys and never needs root.

exit(CLI.run(Array(CommandLine.arguments.dropFirst())))
