import AppKit

/// Lets the menu bar popover appear on whichever Space is in front, another app's full-screen
/// Space included.
///
/// Why this is needed: with the Dock icon on, ChargeGuard is a regular app, and macOS keeps the
/// windows of a regular app on desktop Spaces. The popover's window (collection behaviour
/// `ignoresCycle` only) then opens on a desktop Space while a full-screen app is in front, so
/// the click on the menu bar icon seems to do nothing. A menu-bar-only app (Dock icon off) is
/// not affected, which is why most menu bar apps never notice.
///
/// Both flags are needed — `canJoinAllSpaces` or `fullScreenAuxiliary` alone is not enough —
/// and they must be set before the window is ordered in (`popoverWillShow`), otherwise the
/// popover appears late. Verified over a full-screen test app, with the Dock icon on and with a
/// ChargeGuard window open on the desktop; see docs/ARCHITECTURE.md.
enum PopoverSpaces {
    static let behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

    /// Adds `behavior` to the window's collection behaviour and keeps whatever else it has.
    /// Safe to call repeatedly and with no window.
    static func apply(to window: NSWindow?) {
        guard let window, !window.collectionBehavior.isSuperset(of: behavior) else { return }
        window.collectionBehavior.formUnion(behavior)
    }
}
