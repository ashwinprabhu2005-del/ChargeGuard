import Foundation
import AppKit
import BatteryKit

/// UI surfaces whose visibility drives the refresh rate.
enum AppSurface {
    case popover
    case window
}

// Refresh scheduling.
//
//  - popover or main window visible  → every 5 s (power-source events still update instantly)
//    (the popover's electrical values and app list are sampled every second: AppModel+Live)
//  - otherwise, background updates on → every `prefs.refreshIntervalSeconds`
//  - otherwise                        → every 60 s (keeps the menu bar icon roughly current)
//
// Plug/unplug events (IOPowerSources) and wake from sleep trigger an immediate refresh.
extension AppModel {
    static let visibleRefreshInterval: TimeInterval = 5
    static let idleRefreshInterval: TimeInterval = 60

    var desiredRefreshInterval: TimeInterval {
        let rt = runtime
        if rt.popoverVisible || rt.windowVisible { return Self.visibleRefreshInterval }
        if prefs.backgroundUpdates { return min(max(prefs.refreshIntervalSeconds, 2), 600) }
        return Self.idleRefreshInterval
    }

    /// Called by the status item / window controllers when a surface appears or disappears.
    func setSurfaceVisible(_ surface: AppSurface, _ visible: Bool) {
        guard !isPreview else { return }
        let rt = runtime
        let wasVisible = rt.popoverVisible || rt.windowVisible
        switch surface {
        case .popover: rt.popoverVisible = visible
        case .window: rt.windowVisible = visible
        }
        reschedulePolling()
        updateLiveSampling()
        // Coming into view: show fresh numbers immediately rather than after one interval.
        if visible && !wasVisible { requestRefreshSoon() }
    }

    /// Returns (and clears) a window request made before launch finished.
    func consumePendingWindowRequest() -> Bool {
        let rt = runtime
        defer { rt.pendingWindowRequest = false }
        return rt.pendingWindowRequest
    }

    func reschedulePolling() {
        let rt = runtime
        guard rt.started else { return }
        let interval = desiredRefreshInterval
        if rt.pollTimer != nil, rt.pollInterval == interval { return }
        rt.pollTimer?.invalidate()
        rt.pollInterval = interval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                Task { await self.refreshImpl(background: true) }
            }
        }
        // Allow the system to batch wake-ups; precision does not matter here.
        timer.tolerance = interval * 0.15
        // .common so the icon keeps updating while a menu is open (event tracking mode).
        RunLoop.main.add(timer, forMode: .common)
        rt.pollTimer = timer
    }

    /// Refresh shortly, coalescing bursts (power-source notifications arrive in clusters).
    func requestRefreshSoon(delay: TimeInterval = 0.15) {
        let rt = runtime
        guard rt.coalescedRefreshTask == nil else { return }
        rt.coalescedRefreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self else { return }
            self.runtime.coalescedRefreshTask = nil
            await self.refreshImpl()
        }
    }

    func installSystemObservers() {
        let rt = runtime
        guard rt.observers.isEmpty else { return }

        let monitor = PowerSourceMonitor(queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.requestRefreshSoon() }
        }
        monitor.start()
        rt.powerMonitor = monitor

        let ws = NSWorkspace.shared.notificationCenter
        rt.observers.append(ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // The helper re-applies hardware state on wake; give it a moment first.
                self?.requestRefreshSoon(delay: 2)
            }
        })
        // A battery tool launching/quitting changes the conflict banner.
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            rt.observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.checkForConflictingTools(force: true) }
            })
        }
    }
}
