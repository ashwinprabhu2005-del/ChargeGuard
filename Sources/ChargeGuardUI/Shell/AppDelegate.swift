import AppKit
import SwiftUI
import Observation
import ChargeGuardShared

/// Application delegate: wires the model, menu bar item, main window, URL scheme and
/// notifications together.
///
/// Quitting the app never talks to the helper — charge management continues in the
/// background daemon whether or not the app is running.
@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = AppModel.shared
    private var statusItemController: StatusItemController?
    private var windowController: MainWindowController?
    private var isSecondaryInstance = false

    /// Posted by a second instance to ask the running one to show its window.
    private static let showWindowNotification = Notification.Name(CGConstants.appBundleID + ".showWindow")

    public override init() { super.init() }

    // MARK: Launch

    public func applicationWillFinishLaunching(_ notification: Notification) {
        if handOffToRunningInstance() {
            isSecondaryInstance = true
            return
        }
        // Registered before launch completes so a URL that launched the app is not missed.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        NSApp.mainMenu = MainMenuBuilder.makeMainMenu(target: self)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isSecondaryInstance else { return }

        let windows = MainWindowController(model: model)
        windowController = windows
        model.openWindowHandler = { [weak self] page in
            self?.statusItemController?.closePopover()
            self?.windowController?.show(page: page)
        }

        statusItemController = StatusItemController(model: model)
        model.statusItemNeedsUpdate = { [weak self] in self?.statusItemController?.update() }

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(showWindowRequested(_:)), name: Self.showWindowNotification, object: nil)

        model.start()
        observeOnboardingRequests()

        if !model.prefs.onboardingCompleted {
            windows.show(page: .dashboard)
            model.showOnboarding = true
        } else if model.prefs.showDockIcon && !launchedAsLoginItem {
            // A regular (Dock) app is expected to show a window when the user opens it;
            // at login it stays quietly in the menu bar.
            windows.show()
        }
    }

    /// True when the launch "open application" event says we were started as a login item.
    private var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent else { return false }
        return event.eventID == kAEOpenApplication
            && event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        windowController?.show()
        return true
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false // lives in the menu bar
    }

    public func applicationWillTerminate(_ notification: Notification) {
        guard !isSecondaryInstance else { return }
        DistributedNotificationCenter.default().removeObserver(self)
        model.stopImpl()
    }

    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    // MARK: Single instance

    /// If ChargeGuard is already running, bring it forward and quit this copy.
    private func handOffToRunningInstance() -> Bool {
        guard let bundleID = Bundle.main.bundleIdentifier else { return false } // unbundled dev build
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated }) else { return false }
        other.activate()
        DistributedNotificationCenter.default().postNotificationName(
            Self.showWindowNotification, object: nil, userInfo: nil, deliverImmediately: true)
        DispatchQueue.main.async { NSApp.terminate(nil) }
        return true
    }

    @objc private func showWindowRequested(_ note: Notification) {
        windowController?.show()
    }

    // MARK: Onboarding

    /// Settings can re-open onboarding by setting `showOnboarding`; make sure the window that
    /// hosts the sheet is on screen when that happens.
    private func observeOnboardingRequests() {
        withObservationTracking {
            _ = model.showOnboarding
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.model.showOnboarding, self.windowController?.isVisible != true {
                    self.windowController?.show()
                }
                self.observeOnboardingRequests()
            }
        }
    }

    // MARK: URL scheme

    @objc private func handleGetURL(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        guard let string = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue,
              let url = URL(string: string) else { return }
        URLCommandHandler.handle(url, model: model)
    }

    // MARK: Menu actions

    @objc func showSettings(_ sender: Any?) { model.openMainWindow(.settings) }
    @objc func showHelp(_ sender: Any?) { model.openMainWindow(.help) }
    @objc func showDashboard(_ sender: Any?) { model.openMainWindow(.dashboard) }
    @objc func showChargeControl(_ sender: Any?) { model.openMainWindow(.chargeControl) }
    @objc func toggleTopUp(_ sender: Any?) { model.toggleTopUp() }
    @objc func toggleDischarge(_ sender: Any?) { model.toggleDischarge() }
    @objc func toggleChargeControl(_ sender: Any?) { model.setControlEnabled(!model.config.controlEnabled) }
}

extension AppDelegate: NSMenuItemValidation {
    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleTopUp(_:)):
            item.title = model.isTopUpActive ? "Stop Top Up" : "Top Up to 100%"
            return model.isHelperReady && model.config.controlEnabled
        case #selector(toggleDischarge(_:)):
            item.title = model.isDischargeActive ? "Stop Discharging" : "Discharge to \(model.dischargeTarget)%"
            return model.isHelperReady && model.config.controlEnabled
                && (model.capabilities.supportsDischarge || model.isDischargeActive)
        case #selector(toggleChargeControl(_:)):
            item.title = "Charge Control"
            item.state = model.config.controlEnabled ? .on : .off
            return true
        default:
            return true
        }
    }
}
