import Foundation
import ChargeGuardShared

/// A parsed `chargeguard://…` URL.
///
/// Supported forms (also accepted without the `//`, and with the value as `?value=N`):
///   chargeguard://limit/80      chargeguard://pause/60     chargeguard://open/chargeControl
///   chargeguard://topup         chargeguard://discharge    chargeguard://stop
///   chargeguard://enable        chargeguard://disable      chargeguard://resume
///   chargeguard://calibrate     chargeguard://open
enum URLCommand: Equatable {
    case setLimit(Int)
    case topUp
    case discharge
    case stop
    case enable
    case disable
    case pause(minutes: Int)
    case resume
    case calibrate
    case open(SidebarPage?)

    static let defaultPauseMinutes = 60

    init?(url: URL) {
        guard url.scheme?.lowercased() == CGConstants.urlScheme else { return nil }
        // "chargeguard://limit/80" → host "limit", path "/80";
        // "chargeguard:limit/80"   → no host, path "limit/80".
        var parts: [String] = []
        if let host = url.host(), !host.isEmpty { parts.append(host) }
        parts += url.path(percentEncoded: false).split(separator: "/").map(String.init)
        guard let verb = parts.first?.lowercased() else { return nil }
        let argument = parts.dropFirst().first
            ?? URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first(where: { $0.name == "value" || $0.name == "page" })?.value

        switch verb {
        case "limit", "setlimit":
            guard let n = argument.flatMap({ Int($0) }) else { return nil }
            self = .setLimit(min(max(n, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit))
        case "topup", "top-up": self = .topUp
        case "discharge": self = .discharge
        case "stop": self = .stop
        case "enable", "on": self = .enable
        case "disable", "off": self = .disable
        case "pause":
            let minutes = argument.flatMap { Int($0) } ?? Self.defaultPauseMinutes
            self = .pause(minutes: min(max(minutes, 1), 24 * 60))
        case "resume": self = .resume
        case "calibrate", "calibration": self = .calibrate
        case "open", "show":
            self = .open(argument.flatMap(Self.page(named:)))
        default:
            return nil
        }
    }

    /// Accepts raw values ("chargeControl"), kebab/snake case ("charge-control") and a few
    /// short aliases ("sleep", "energy").
    static func page(named raw: String) -> SidebarPage? {
        let key = raw.lowercased().filter { $0.isLetter }
        if let page = SidebarPage.allCases.first(where: { $0.rawValue.lowercased() == key }) { return page }
        switch key {
        case "home", "main": return .dashboard
        case "charge", "charging", "limit": return .chargeControl
        case "sleep": return .sleepBehavior
        case "energy", "power": return .energyUse
        case "schedules", "automation", "automations": return .schedule
        case "shortcut", "intents", "url": return .shortcuts
        case "menu", "statusbar", "menubaricon": return .menubar
        case "appearance": return .other
        case "preferences", "prefs", "helper": return .settings
        case "faq", "support": return .help
        default: return nil
        }
    }
}

@MainActor
enum URLCommandHandler {
    /// Executes a URL. Returns false when the URL is not a ChargeGuard command.
    @discardableResult
    static func handle(_ url: URL, model: AppModel) -> Bool {
        guard let command = URLCommand(url: url) else {
            if url.scheme?.lowercased() == CGConstants.urlScheme {
                model.reportError("Unknown ChargeGuard link: \(url.absoluteString)")
            }
            return false
        }
        switch command {
        case .setLimit(let n): model.perform(.setLimit, value: n)
        case .topUp: model.perform(.startTopUp)
        case .discharge: model.perform(.startDischarge)
        case .stop: model.stopActiveActions()
        case .enable: model.perform(.enableControl)
        case .disable: model.perform(.disableControl)
        case .pause(let minutes): model.perform(.pauseCharging, value: minutes)
        case .resume: model.perform(.resumeCharging)
        case .calibrate: model.perform(.startCalibration)
        case .open(let page): model.openMainWindow(page ?? model.selectedPage)
        }
        return true
    }
}
