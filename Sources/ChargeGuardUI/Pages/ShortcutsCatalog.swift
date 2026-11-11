import Foundation
import ChargeGuardShared

/// Static content for the Shortcuts page: Shortcuts-app actions, URL-scheme links and CLI
/// examples. Kept separate from the views so the copy is easy to review.
enum ShortcutsCatalog {
    struct Item: Identifiable, Sendable {
        let symbol: String
        let title: String
        let detail: String
        var id: String { title }
    }

    struct Snippet: Identifiable, Sendable {
        let text: String
        let detail: String
        var id: String { text }
    }

    /// Actions provided to the Shortcuts app (App Intents).
    static let appActions: [Item] = [
        Item(symbol: "gauge.with.dots.needle.67percent", title: "Set Charge Limit",
             detail: "Choose a limit between 20% and 100%."),
        Item(symbol: "bolt.fill", title: "Top Up",
             detail: "Charge to 100% once, then return to the limit."),
        Item(symbol: "battery.25percent", title: "Discharge",
             detail: "Run from the battery down to the limit while plugged in."),
        Item(symbol: "stop.fill", title: "Stop",
             detail: "End a running top up or discharge."),
        Item(symbol: "power", title: "Enable Charge Control",
             detail: "Turn charge management on."),
        Item(symbol: "power.dotted", title: "Disable Charge Control",
             detail: "Hand charging back to macOS."),
        Item(symbol: "pause.fill", title: "Pause Charging",
             detail: "Hold charging for a number of minutes."),
        Item(symbol: "battery.100percent", title: "Get Battery Status",
             detail: "Returns percentage, mode and charging state."),
    ]

    private static let scheme = CGConstants.urlScheme

    /// `chargeguard://…` links handled by the app.
    static let urls: [Snippet] = [
        Snippet(text: "\(scheme)://limit/80", detail: "Set the charge limit to 80%"),
        Snippet(text: "\(scheme)://topup", detail: "Top up to 100% once"),
        Snippet(text: "\(scheme)://discharge", detail: "Discharge to the current limit"),
        Snippet(text: "\(scheme)://stop", detail: "Stop a top up or discharge"),
        Snippet(text: "\(scheme)://enable", detail: "Turn charge control on"),
        Snippet(text: "\(scheme)://disable", detail: "Turn charge control off"),
        Snippet(text: "\(scheme)://pause/60", detail: "Pause charging for 60 minutes"),
        Snippet(text: "\(scheme)://resume", detail: "Resume charging"),
        Snippet(text: "\(scheme)://calibrate", detail: "Start battery calibration"),
        Snippet(text: "\(scheme)://open/dashboard", detail: "Open ChargeGuard at a page"),
    ]

    /// Page names accepted by `chargeguard://open/<page>`.
    static var openablePages: String {
        SidebarPage.allCases.map(\.rawValue).joined(separator: ", ")
    }

    /// `chargeguard` command-line examples.
    static let commands: [Snippet] = [
        Snippet(text: "chargeguard status", detail: "Battery, mode and helper state"),
        Snippet(text: "chargeguard limit 80", detail: "Set the charge limit"),
        Snippet(text: "chargeguard topup", detail: "Top up to 100% once"),
        Snippet(text: "chargeguard discharge", detail: "Discharge to the limit"),
        Snippet(text: "chargeguard stop", detail: "Stop top up or discharge"),
        Snippet(text: "chargeguard pause 60", detail: "Pause charging for 60 minutes"),
        Snippet(text: "chargeguard resume", detail: "Resume charging"),
        Snippet(text: "chargeguard enable", detail: "Turn charge control on"),
        Snippet(text: "chargeguard disable", detail: "Turn charge control off"),
        Snippet(text: "chargeguard calibrate", detail: "Start calibration"),
        Snippet(text: "chargeguard led off", detail: "Turn the MagSafe LED off"),
        Snippet(text: "chargeguard history 24", detail: "Battery history for the last 24 h"),
    ]
}
