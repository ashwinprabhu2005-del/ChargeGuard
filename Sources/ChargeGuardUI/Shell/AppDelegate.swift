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
    /// URLs that arrived before launch finished (a URL that launched the app is delivered
    /// before `applicationDidFinishLaunching`); replayed once everything is set up.
    private var pendingURLs: [URL] = []
    private var finishedLaunching = false
    /// This launch was caused by a URL (or another non-default reason): stay in the background.
    private var launchedForURL = false

    /// Posted by a second instance to ask the running one to show its window.
    private static let showWindowNotification = Notification.Name(CGConstants.appBundleID + ".showWindow")
    /// Posted by a second instance with a `chargeguard://` URL it received (userInfo "url").
    private static let forwardURLNotification = Notification.Name(CGConstants.appBundleID + ".forwardURL")

    public override init() { super.init() }

    // MARK: Launch

    public func applicationWillFinishLaunching(_ notification: Notification) {
        // Registered before launch completes so a URL that launched the app is not missed
        // (a second instance forwards it to the running one).
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleGetURL(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
        if runningInstance() != nil {
            isSecondaryInstance = true
            return
        }
        NSApp.mainMenu = MainMenuBuilder.makeMainMenu(target: self)
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if isSecondaryInstance {
            handOffToRunningInstance()
            return
        }
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true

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

        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(forwardedURLReceived(_:)), name: Self.forwardURLNotification, object: nil)

        model.start()
        observeOnboardingRequests()
        finishedLaunching = true

        // Launched to run a URL or a Shortcuts action: do that quietly, without a window.
        let background = launchedForURL || !isDefaultLaunch || launchedAsLoginItem
        if !model.prefs.onboardingCompleted && !background {
            windows.show(page: .dashboard)
            model.showOnboarding = true
        } else if model.consumePendingWindowRequest() {
            windows.show(page: model.selectedPage)
        } else if model.prefs.showDockIcon && !background {
            // A regular (Dock) app is expected to show a window when the user opens it;
            // at login it stays quietly in the menu bar.
            windows.show()
        }

        let urls = pendingURLs
        pendingURLs.removeAll()
        for url in urls { URLCommandHandler.handle(url, model: model) }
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

    /// Another running ChargeGuard (same bundle identifier), if any.
    private func runningInstance() -> NSRunningApplication? {
        guard let bundleID = Bundle.main.bundleIdentifier else { return nil } // unbundled dev build
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated })
    }

    /// Second copy: pass any URLs it received to the running instance (or ask it to show its
    /// window for a plain launch), then quit. Runs after the launch URL was delivered.
    private func handOffToRunningInstance() {
        let center = DistributedNotificationCenter.default()
        if pendingURLs.isEmpty {
            runningInstance()?.activate()
            center.postNotificationName(Self.showWindowNotification, object: nil, userInfo: nil, deliverImmediately: true)
        } else {
            for url in pendingURLs {
                center.postNotificationName(Self.forwardURLNotification, object: nil,
                                            userInfo: ["url": url.absoluteString], deliverImmediately: true)
            }
            pendingURLs.removeAll()
        }
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }

    @objc private func showWindowRequested(_ note: Notification) {
        windowController?.show()
    }

    @objc private func forwardedURLReceived(_ note: Notification) {
        guard let string = note.userInfo?["url"] as? String, let url = URL(string: string),
              url.scheme?.lowercased() == CGConstants.urlScheme else { return }
        URLCommandHandler.handle(url, model: model)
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
        guard finishedLaunching, !isSecondaryInstance else {
            // Before launch finished the model is not started and there is no window yet.
            launchedForURL = true
            pendingURLs.append(url)
            return
        }
        URLCommandHandler.handle(url, model: model)
    }

    // MARK: Menu actions

    @objc func showSettings(_ sender: Any?) { model.openMainWindow(.settings) }
    @objc func showHelp(_ sender: Any?) { model.openMainWindow(.help) }
    @objc func showDashboard(_ sender: Any?) { model.openMainWindow(.dashboard) }
    @objc func showChargeControl(_ sender: Any?) { model.openMainWindow(.chargeControl) }
    /// Menu items carry the page's raw value as `representedObject`.
    @objc func showPage(_ sender: Any?) {
        guard let raw = (sender as? NSMenuItem)?.representedObject as? String, let page = SidebarPage(rawValue: raw) else { return }
        model.openMainWindow(page)
    }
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
            item.toolTip = model.dischargeUnavailableReason
            return model.isDischargeActive || model.canStartDischarge
        case #selector(toggleChargeControl(_:)):
            item.title = "Charge Control Enabled"
            item.state = model.config.controlEnabled ? .on : .off
            item.toolTip = model.isHelperReady ? nil : "Not active until the helper is installed"
            return true
        default:
            return true
        }
    }
}
