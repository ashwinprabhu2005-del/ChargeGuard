import AppKit
import ChargeGuardShared

/// Builds the status item's right-click menu from the current model state. A fresh menu is
/// built for every click so titles and enabled states are always current.
@MainActor
final class StatusMenuBuilder: NSObject {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init()
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false

        // Header: current state (informational).
        let header = NSMenuItem(title: headerTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let status = NSMenuItem(title: model.statusMessage, action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        menu.addItem(.separator())

        menu.addItem(item("Open ChargeGuard…", symbol: "square.grid.2x2", key: "o", action: #selector(openWindow)))
        menu.addItem(.separator())

        let ready = model.isHelperReady
        let controlOn = model.config.controlEnabled
        if !ready {
            let install = item(model.helperOperationInProgress ? "Installing Helper…" : "Install Helper…",
                               symbol: "lock.shield", action: #selector(installHelper))
            install.isEnabled = !model.helperOperationInProgress
            menu.addItem(install)
            menu.addItem(.separator())
        }

        let topUp = item(model.isTopUpActive ? "Stop Top Up" : "Top Up to 100%",
                         symbol: model.isTopUpActive ? "stop.circle" : "plus.circle", action: #selector(toggleTopUp))
        topUp.isEnabled = ready && controlOn
        menu.addItem(topUp)

        let discharge = item(model.isDischargeActive ? "Stop Discharging" : "Discharge to \(model.dischargeTarget)%",
                             symbol: model.isDischargeActive ? "stop.circle" : "minus.circle", action: #selector(toggleDischarge))
        discharge.isEnabled = model.isDischargeActive || model.canStartDischarge
        discharge.toolTip = model.dischargeUnavailableReason
        menu.addItem(discharge)

        let paused = model.isChargingPaused
        let pause = item(paused ? "Resume Charging" : "Pause Charging for 1 Hour",
                         symbol: paused ? "play.circle" : "pause.circle", action: #selector(togglePause))
        pause.isEnabled = ready && controlOn
        menu.addItem(pause)

        menu.addItem(.separator())
        menu.addItem(limitMenuItem(enabled: controlOn))
        let hold = holdValue
        let holdItem = item("Hold at \(hold)%", symbol: "pin", action: #selector(holdAtCurrent))
        holdItem.isEnabled = controlOn && model.battery.hasBattery && hold != model.config.chargeLimit
        holdItem.toolTip = "Set the charge limit to the current battery level"
        menu.addItem(holdItem)

        menu.addItem(.separator())
        let control = item("Charge Control Enabled", symbol: "power", action: #selector(toggleControl))
        control.state = controlOn ? .on : .off
        if !ready { control.toolTip = "Not active until the helper is installed" }
        menu.addItem(control)

        menu.addItem(.separator())
        menu.addItem(item("Settings…", symbol: "gearshape", key: ",", action: #selector(openSettings)))
        menu.addItem(item("Quit ChargeGuard", symbol: nil, key: "q", action: #selector(quit)))
        return menu
    }

    private var headerTitle: String {
        let b = model.battery
        guard b.hasBattery else { return "ChargeGuard" }
        var parts = ["Battery \(model.displayPercent)%"]
        if model.config.controlEnabled && model.config.chargeLimit < 100 {
            parts.append("Limit \(model.config.chargeLimit)%")
        }
        return parts.joined(separator: " · ")
    }

    /// "Charge Limit ▸" with the preset values (checkmark on the current limit).
    private func limitMenuItem(enabled: Bool) -> NSMenuItem {
        let parent = NSMenuItem(title: "Charge Limit", action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: "battery.75percent", accessibilityDescription: nil)
        let submenu = NSMenu(title: "Charge Limit")
        submenu.autoenablesItems = false
        var values = Set(model.prefs.limitPresets.map {
            min(max($0, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
        })
        values.insert(model.config.chargeLimit)
        for value in values.sorted() {
            let entry = NSMenuItem(title: value >= 100 ? "100% (no limit)" : "\(value)%", action: #selector(setLimit(_:)),
                                   keyEquivalent: "")
            entry.target = self
            entry.tag = value
            entry.state = value == model.config.chargeLimit ? .on : .off
            entry.isEnabled = enabled
            submenu.addItem(entry)
        }
        parent.submenu = submenu
        parent.isEnabled = enabled
        return parent
    }

    /// The current battery level as a valid limit.
    private var holdValue: Int {
        min(max(model.controlPercent, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
    }

    private func item(_ title: String, symbol: String?, key: String = "", action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    // MARK: Actions

    @objc private func openWindow() { model.openMainWindow(nil) }
    @objc private func openSettings() { model.openMainWindow(.settings) }
    @objc private func installHelper() { Task { await model.installHelper() } }
    @objc private func toggleTopUp() { model.toggleTopUp() }
    @objc private func toggleDischarge() { model.toggleDischarge() }
    @objc private func togglePause() {
        if model.isChargingPaused { model.perform(.resumeCharging) } else { model.perform(.pauseCharging, value: 60) }
    }
    @objc private func toggleControl() { model.setControlEnabled(!model.config.controlEnabled) }
    @objc private func setLimit(_ sender: NSMenuItem) { model.perform(.setLimit, value: sender.tag) }
    @objc private func holdAtCurrent() { model.perform(.setLimit, value: holdValue) }
    @objc private func quit() { NSApp.terminate(nil) }
}
