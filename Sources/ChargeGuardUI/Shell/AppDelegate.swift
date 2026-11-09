import AppKit
import SwiftUI

// PLACEHOLDER — owned by the App Shell agent. Keep: public final class AppDelegate.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    public override init() { super.init() }
    public func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.start()
    }
}
