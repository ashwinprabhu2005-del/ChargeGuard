import AppKit
import SwiftUI
import ChargeGuardShared

/// Creates and shows the main window. Closing it releases the window and its SwiftUI tree, so a
/// closed window costs no CPU (SwiftUI would otherwise keep re-rendering the hidden dashboard on
/// every model refresh). Reopening rebuilds it at the saved frame; the selected page lives in
/// the model, so it is kept.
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
        reportVisibility()
        // Ordering in and activation finish asynchronously; check again once they have.
        DispatchQueue.main.async { [weak self] in self?.reportVisibility() }
    }

    /// Visible = on screen and not fully covered, minimised or on another Space. Drives the
    /// fast 2 s refresh, so a window that never made it on screen must not count.
    private func reportVisibility() {
        guard let window else { return }
        model.setSurfaceVisible(.window, window.isVisible && window.occlusionState.contains(.visible))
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
        // No saved window state: a plain launch must stay a "default launch" (AppDelegate
        // keeps URL and Shortcuts launches in the background based on that).
        window.isRestorable = false
        window.delegate = self

        let hosting = NSHostingController(rootView: MainWindowView(model: model))
        // The window decides the size and `contentMinSize` enforces the minimum. Letting
        // SwiftUI report its minimum size (`.minSize`) made AppKit re-measure the whole page
        // tree on every update — about half of the window's CPU time while it is open.
        hosting.sizingOptions = []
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
                guard let self, window != nil else { return }
                self.reportVisibility()
            }
        }
        return window
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        model.setSurfaceVisible(.window, false)
        // Closing the window ends the onboarding sheet too; it reappears next launch until done.
        if model.showOnboarding { model.showOnboarding = false }
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
            self.occlusionObserver = nil
        }
        // Release after AppKit has finished closing the window.
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window, !window.isVisible else { return }
            window.contentViewController = nil
            window.delegate = nil
            self.window = nil
        }
    }
}
