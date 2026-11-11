import AppKit
import SwiftUI
import ChargeGuardShared

/// Creates (once) and shows the main window. The window is reused: closing it only orders it
/// out, so reopening is instant and keeps the selected page.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    static let autosaveName = "ChargeGuardMainWindow"
    static let defaultSize = NSSize(width: 920, height: 700)
    static let minimumSize = NSSize(width: 760, height: 560)

    private let model: AppModel
    private var window: NSWindow?
    private var occlusionObserver: NSObjectProtocol?

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(page: SidebarPage? = nil) {
        if let page { model.selectedPage = page }
        let window = self.window ?? makeWindow()
        self.window = window
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        model.setSurfaceVisible(.window, true)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = CGConstants.appName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.tabbingMode = .disallowed
        window.delegate = self

        let hosting = NSHostingController(rootView: MainWindowView(model: model))
        // The window, not SwiftUI, decides the size; SwiftUI only contributes the minimum.
        hosting.sizingOptions = [.minSize]
        window.contentViewController = hosting
        window.contentMinSize = Self.minimumSize
        window.setContentSize(Self.defaultSize)

        // Restore the last frame if there is one; otherwise centre at the default size.
        window.setFrameAutosaveName(Self.autosaveName)
        if !window.setFrameUsingName(Self.autosaveName) {
            window.center()
        }

        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                guard let self, let window else { return }
                // Visible = on screen and not fully covered/minimised/on another Space.
                self.model.setSurfaceVisible(.window, window.isVisible && window.occlusionState.contains(.visible))
            }
        }
        return window
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        model.setSurfaceVisible(.window, false)
        // Closing the window ends the onboarding sheet too; it reappears next launch until done.
        if model.showOnboarding { model.showOnboarding = false }
    }
}
