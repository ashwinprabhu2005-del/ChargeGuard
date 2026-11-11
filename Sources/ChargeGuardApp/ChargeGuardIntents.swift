import AppIntents
import Foundation
import ChargeGuardShared
import ChargeGuardUI
import BatteryKit

// Shortcuts actions. They talk to the root helper directly over its socket (the same
// whitelisted commands the app and CLI use), so they work without opening any window.

/// Errors surfaced to the Shortcuts app with a readable message.
struct ChargeGuardIntentError: Error, CustomLocalizedStringResourceConvertible {
    let message: String
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
}

/// Shared plumbing for the intents.
enum IntentHelper {
    @discardableResult
    static func run(_ command: HelperCommand, value: Int? = nil) async throws -> HelperStatus {
        do {
            let response = try await HelperClient().sendAsync(.run(command, value: value))
            guard let status = response.status else {
                throw ChargeGuardIntentError(message: "The ChargeGuard helper sent an incomplete reply.")
            }
            return status
        } catch let error as HelperClientError {
            throw ChargeGuardIntentError(message: message(for: error))
        }
    }

    static func message(for error: HelperClientError) -> String {
        switch error {
        case .notInstalled:
            return "The ChargeGuard helper isn't installed. Open ChargeGuard and install it first."
        default:
            return error.errorDescription ?? "The ChargeGuard helper could not be reached."
        }
    }
}

// MARK: - Charge limit

struct SetChargeLimitIntent: AppIntent {
    static let title: LocalizedStringResource = "Set Charge Limit"
    static let description = IntentDescription("Sets the battery level at which ChargeGuard stops charging.")

    @Parameter(title: "Limit (%)", description: "Charge limit between 20% and 100%.",
               default: 80, inclusiveRange: (20, 100))
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Set charge limit to \(\.$limit)%")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let value = min(max(limit, CGConstants.minimumChargeLimit), CGConstants.maximumChargeLimit)
        let status = try await IntentHelper.run(.setLimit, value: value)
        return .result(dialog: "Charge limit set to \(status.config.chargeLimit)%.")
    }
}

// MARK: - One-off actions

struct TopUpIntent: AppIntent {
    static let title: LocalizedStringResource = "Top Up Battery"
    static let description = IntentDescription("Charges to 100% once. The charge limit applies again after you unplug.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentHelper.run(.startTopUp)
        return .result(dialog: "Topping up to 100%.")
    }
}

struct DischargeIntent: AppIntent {
    static let title: LocalizedStringResource = "Discharge to Limit"
    static let description = IntentDescription("Runs the Mac from its battery down to the charge limit while the adapter stays connected.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let status = try await IntentHelper.run(.startDischarge)
        let target = max(status.config.chargeLimit, CGConstants.dischargeFloorPercent)
        return .result(dialog: "Discharging to \(target)%.")
    }
}

struct StopIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop Top Up or Discharge"
    static let description = IntentDescription("Stops a running Top Up or Discharge and returns to the normal charge limit.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentHelper.run(.stopTopUp)
        try await IntentHelper.run(.stopDischarge)
        return .result(dialog: "Back to the normal charge limit.")
    }
}

// MARK: - Master switch & pause

struct EnableChargeControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Enable Charge Control"
    static let description = IntentDescription("Turns ChargeGuard's charge management on.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let status = try await IntentHelper.run(.enableControl)
        return .result(dialog: "Charge control is on (limit \(status.config.chargeLimit)%).")
    }
}

struct DisableChargeControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Disable Charge Control"
    static let description = IntentDescription("Turns charge management off so macOS charges normally.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentHelper.run(.disableControl)
        return .result(dialog: "Charge control is off. macOS charges normally.")
    }
}

struct PauseChargingIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause Charging"
    static let description = IntentDescription("Pauses charging for a number of minutes, then resumes automatically.")

    @Parameter(title: "Minutes", description: "How long to pause (1–1440 minutes).",
               default: 60, inclusiveRange: (1, 1440))
    var minutes: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Pause charging for \(\.$minutes) minutes")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let value = min(max(minutes, 1), 24 * 60)
        try await IntentHelper.run(.pauseCharging, value: value)
        return .result(dialog: "Charging paused for \(value) minutes.")
    }
}

struct ResumeChargingIntent: AppIntent {
    static let title: LocalizedStringResource = "Resume Charging"
    static let description = IntentDescription("Ends a charging pause right away.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentHelper.run(.resumeCharging)
        return .result(dialog: "Charging resumed.")
    }
}

struct StartCalibrationIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Battery Calibration"
    static let description = IntentDescription("Starts the 6–10 hour calibration routine: charge to 100%, discharge to 10%, charge to 100%, hold, then return to the limit. The adapter must stay connected.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await IntentHelper.run(.startCalibration)
        return .result(dialog: "Calibration started. Keep the power adapter connected.")
    }
}

/// Opens the ChargeGuard window. Handy with a keyboard shortcut assigned in the Shortcuts app.
struct OpenChargeGuardIntent: AppIntent {
    static let title: LocalizedStringResource = "Open ChargeGuard"
    static let description = IntentDescription("Opens the ChargeGuard window at the dashboard.")
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.openMainWindow(.dashboard)
        return .result()
    }
}

// MARK: - Status

struct GetBatteryStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Battery Status"
    static let description = IntentDescription("Returns the battery level, charging state and charge limit as text.")

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = await Self.statusText()
        return .result(value: text, dialog: IntentDialog(stringLiteral: text))
    }

    static func statusText() async -> String {
        if let status = try? await HelperClient().sendAsync(.status).status {
            var parts: [String] = []
            if let reading = status.reading { parts.append("Battery \(reading.percent)%") }
            parts.append(status.statusMessage.isEmpty ? status.mode.title : status.statusMessage)
            if status.config.controlEnabled {
                parts.append(status.config.chargeLimit >= 100 ? "No limit" : "Limit \(status.config.chargeLimit)%")
            } else {
                parts.append("Charge control off")
            }
            return parts.joined(separator: " · ")
        }
        // Helper not reachable: report what the battery itself says.
        let snapshot = await Task.detached { BatteryReader.snapshot() }.value
        guard snapshot.hasBattery else { return "No battery found. ChargeGuard's helper is not running." }
        let state = snapshot.isCharging ? "Charging" : (snapshot.externalConnected ? "Plugged in" : "On battery")
        return "Battery \(snapshot.percent)% · \(state) · Helper not running (no limit enforced)"
    }
}

// MARK: - Suggested shortcuts

struct ChargeGuardShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: GetBatteryStatusIntent(),
                    phrases: ["Get battery status in \(.applicationName)", "\(.applicationName) battery status"],
                    shortTitle: "Battery Status", systemImageName: "battery.75percent")
        AppShortcut(intent: SetChargeLimitIntent(),
                    phrases: ["Set charge limit in \(.applicationName)", "Change the \(.applicationName) limit"],
                    shortTitle: "Set Charge Limit", systemImageName: "slider.horizontal.3")
        AppShortcut(intent: TopUpIntent(),
                    phrases: ["Top up with \(.applicationName)", "Charge to full with \(.applicationName)"],
                    shortTitle: "Top Up", systemImageName: "plus.circle")
        AppShortcut(intent: DischargeIntent(),
                    phrases: ["Discharge with \(.applicationName)"],
                    shortTitle: "Discharge", systemImageName: "minus.circle")
        AppShortcut(intent: StopIntent(),
                    phrases: ["Stop \(.applicationName) top up or discharge"],
                    shortTitle: "Stop", systemImageName: "stop.circle")
        AppShortcut(intent: PauseChargingIntent(),
                    phrases: ["Pause charging with \(.applicationName)"],
                    shortTitle: "Pause Charging", systemImageName: "pause.circle")
        AppShortcut(intent: ResumeChargingIntent(),
                    phrases: ["Resume charging with \(.applicationName)"],
                    shortTitle: "Resume Charging", systemImageName: "play.circle")
        AppShortcut(intent: OpenChargeGuardIntent(),
                    phrases: ["Open \(.applicationName)", "Show \(.applicationName)"],
                    shortTitle: "Open ChargeGuard", systemImageName: "square.grid.2x2")
        AppShortcut(intent: EnableChargeControlIntent(),
                    phrases: ["Turn on \(.applicationName)", "Enable \(.applicationName) charge control"],
                    shortTitle: "Enable Charge Control", systemImageName: "power")
        AppShortcut(intent: DisableChargeControlIntent(),
                    phrases: ["Turn off \(.applicationName)", "Disable \(.applicationName) charge control"],
                    shortTitle: "Disable Charge Control", systemImageName: "power.dotted")
    }
}
