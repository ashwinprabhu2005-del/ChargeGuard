import AppKit
import ChargeGuardUI

// Thin entry point. All logic lives in ChargeGuardUI.AppDelegate.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) {
        app.run()
    }
}
