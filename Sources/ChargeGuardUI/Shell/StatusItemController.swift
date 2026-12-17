import AppKit
import SwiftUI
import Observation
import ChargeGuardShared

/// Owns the menu bar item: renders the icon, shows the popover on left click and the quick
/// menu on right click (or control-click).
@MainActor
final class StatusItemController: NSObject {
    private let model: AppModel
    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private var outsideClickMonitor: Any?
    private var lastContent: StatusIconRenderer.Content?
    private lazy var menuBuilder = StatusMenuBuilder(model: model)

    init(model: AppModel) {
        self.model = model
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusItem.autosaveName = "ChargeGuardStatusItem"
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageOnly
        }

        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self
        // The popover's SwiftUI content is created on open and released on close, so a closed
        // popover never re-renders when the model refreshes in the background.

        update()
        observeModel()
    }

    var isPopoverShown: Bool { popover.isShown }

    // MARK: Icon

    /// Re-renders the icon if anything it depends on changed.
    func update() {
        let content = StatusIconRenderer.content(for: model)
        guard let button = statusItem.button else { return }
        if content != lastContent {
            lastContent = content
            button.image = StatusIconRenderer.image(for: content)
            button.setAccessibilityLabel(content.accessibilityLabel)
        }
        button.toolTip = "ChargeGuard — \(model.statusMessage)"
    }

    /// Observation-driven refresh: any model property read while building the icon content
    /// re-triggers an update when it changes. `onChange` fires before the new value is
    /// stored, so the update hops to the next main-actor turn.
    private func observeModel() {
        withObservationTracking {
            _ = StatusIconRenderer.content(for: model)
            _ = model.statusMessage
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.update()
                self?.observeModel()
            }
        }
    }

    // MARK: Clicks

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isSecondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if isSecondary {
            showMenu()
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        popover.isShown ? closePopover() : showPopover()
    }

    func showPopover() {
        guard let button = statusItem.button, !popover.isShown else { return }
        // Follow the app's appearance preference (nil = system).
        popover.appearance = NSApp.appearance
        if popover.contentViewController == nil {
            let hosting = NSHostingController(rootView: PopoverView(model: model))
            // Let the popover follow the SwiftUI content height (rows are optional).
            hosting.sizingOptions = [.preferredContentSize]
            popover.contentViewController = hosting
        }
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Also set in popoverWillShow (the point that matters); repeated here in case AppKit
        // swapped the window in between.
        PopoverSpaces.apply(to: popover.contentViewController?.view.window)
        popover.contentViewController?.view.window?.makeKey()
    }

    func closePopover() {
        if popover.isShown { popover.performClose(nil) }
    }

    private func showMenu() {
        closePopover()
        let menu = menuBuilder.makeMenu()
        // Assigning the menu temporarily and re-clicking is the supported way to pop a menu
        // from a status item without making it the default left-click behaviour.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }
}

extension StatusItemController: NSPopoverDelegate {
    func popoverWillShow(_ notification: Notification) {
        // Before the window is ordered in: otherwise a popover opened while another app is
        // full-screen lands on a desktop Space and never shows (see PopoverSpaces).
        PopoverSpaces.apply(to: popover.contentViewController?.view.window)
        statusItem.button?.highlight(true)
        model.setSurfaceVisible(.popover, true)
        // .transient closes on clicks inside our own app; clicks in other apps or on the
        // desktop are only seen by a global monitor.
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.closePopover() }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        statusItem.button?.highlight(false)
        model.setSurfaceVisible(.popover, false)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        // Drop the SwiftUI tree once the close animation is done (see init).
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.popover.isShown else { return }
            self.popover.contentViewController = nil
        }
    }
}
