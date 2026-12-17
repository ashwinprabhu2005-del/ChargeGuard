import XCTest
import AppKit
@testable import ChargeGuardUI

/// The menu bar popover has to be able to show over another app's full-screen Space. That needs
/// the popover window to join every Space and be a full-screen auxiliary; the live check (a
/// full-screen test app, then a click on the menu bar icon) lives in docs/ARCHITECTURE.md.
@MainActor
final class PopoverSpacesTests: XCTestCase {
    private func makeWindow(_ behavior: NSWindow.CollectionBehavior = []) -> NSWindow {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 120, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: true)
        window.collectionBehavior = behavior
        return window
    }

    func testThePopoverWindowJoinsEverySpaceFullScreenOnesIncluded() {
        let window = makeWindow()
        PopoverSpaces.apply(to: window)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    /// Either flag alone leaves the popover invisible over a full-screen app (measured), so
    /// neither may be dropped from the constant.
    func testBothFlagsAreRequired() {
        XCTAssertEqual(PopoverSpaces.behavior, [.canJoinAllSpaces, .fullScreenAuxiliary])
    }

    func testWhatTheWindowAlreadyHasIsKept() {
        // AppKit's popover window starts out with ignoresCycle.
        let window = makeWindow(.ignoresCycle)
        PopoverSpaces.apply(to: window)
        XCTAssertTrue(window.collectionBehavior.contains(.ignoresCycle))
        XCTAssertTrue(window.collectionBehavior.isSuperset(of: PopoverSpaces.behavior))
    }

    func testApplyingTwiceChangesNothingMore() {
        let window = makeWindow(.ignoresCycle)
        PopoverSpaces.apply(to: window)
        let once = window.collectionBehavior
        PopoverSpaces.apply(to: window)
        XCTAssertEqual(window.collectionBehavior, once)
    }

    func testNoWindowIsNotAnError() {
        PopoverSpaces.apply(to: nil)
    }
}
