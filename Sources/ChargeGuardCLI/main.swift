import Foundation

// `chargeguard` — command-line front end for ChargeGuard.
//
// Read-only commands (battery, smc, version, help) work without the helper. Everything that
// changes charging behaviour is forwarded to the root helper over its Unix socket; the CLI
// never needs root for that. The one exception is `restore-defaults`, a recovery command that
// the uninstaller runs as root once the helper has stopped. It only ever writes the macOS
// default values (charging allowed, adapter input enabled, LED under system control).

exit(CLI.run(Array(CommandLine.arguments.dropFirst())))
