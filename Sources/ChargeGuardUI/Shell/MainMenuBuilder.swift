import AppKit
import ChargeGuardShared

/// The app is created without a nib, so the standard main menu (and with it ⌘Q, ⌘W, ⌘,,
/// and copy/paste in text fields) has to be built in code.
@MainActor
enum MainMenuBuilder {
    static func makeMainMenu(target: AppDelegate) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenuItem(appMenu(target: target)))
        main.addItem(submenuItem(editMenu()))
        main.addItem(submenuItem(controlMenu(target: target)))
        let window = windowMenu()
        main.addItem(submenuItem(window))
        let help = helpMenu(target: target)
        main.addItem(submenuItem(help))
        NSApp.windowsMenu = window
        NSApp.helpMenu = help
        return main
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private static func appMenu(target: AppDelegate) -> NSMenu {
        let name = CGConstants.appName
        let menu = NSMenu(title: name)
        menu.addItem(withTitle: "About \(name)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        let settings = NSMenuItem(title: "Settings…", action: #selector(AppDelegate.showSettings(_:)), keyEquivalent: ",")
        settings.target = target
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide \(name)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = menu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        menu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = menu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(.separator())
        menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        return menu
    }

    /// Sidebar pages reachable with ⌘1…⌘9 (in sidebar order).
    static let shortcutPages: [SidebarPage] = [.dashboard, .chargeControl, .sleepBehavior, .energyUse,
                                               .schedule, .shortcuts, .popover, .menubar, .other]

    private static func controlMenu(target: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "Battery")
        for (index, page) in shortcutPages.enumerated() {
            let item = NSMenuItem(title: "Show \(page.title)", action: #selector(AppDelegate.showPage(_:)),
                                  keyEquivalent: "\(index + 1)")
            item.representedObject = page.rawValue
            item.target = target
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let actions: [(String, Selector, String)] = [
            ("Top Up to 100%", #selector(AppDelegate.toggleTopUp(_:)), "u"),
            ("Discharge", #selector(AppDelegate.toggleDischarge(_:)), "d"),
        ]
        for (title, action, key) in actions {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = target
            item.keyEquivalentModifierMask = [.command, .shift]
            menu.addItem(item)
        }
        menu.addItem(.separator())
        // The master switch: a checkmark item whose title says what the checkmark means.
        let toggle = NSMenuItem(title: "Charge Control Enabled", action: #selector(AppDelegate.toggleChargeControl(_:)),
                                keyEquivalent: "")
        toggle.target = target
        menu.addItem(toggle)
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        return menu
    }

    private static func helpMenu(target: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "Help")
        let help = NSMenuItem(title: "\(CGConstants.appName) Help", action: #selector(AppDelegate.showHelp(_:)), keyEquivalent: "?")
        help.target = target
        menu.addItem(help)
        return menu
    }
}
