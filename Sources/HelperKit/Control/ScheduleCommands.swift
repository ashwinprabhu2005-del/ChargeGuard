import Foundation
import ChargeGuardShared

/// Maps scheduled automations onto the same commands the app and CLI send, so a schedule
/// behaves exactly like the user pressing the button at that time.
enum ScheduleCommands {
    static func command(for entry: ScheduleEntry) -> (command: HelperCommand, value: Int?) {
        switch entry.action {
        case .setLimit: return (.setLimit, entry.value)
        case .topUp: return (.startTopUp, nil)
        case .discharge: return (.startDischarge, nil)
        case .startCalibration: return (.startCalibration, nil)
        case .enableControl: return (.enableControl, nil)
        case .disableControl: return (.disableControl, nil)
        case .pauseCharging: return (.pauseCharging, entry.value)
        case .resumeCharging: return (.resumeCharging, nil)
        }
    }

    /// Name used in logs and the `.scheduleFired` event.
    static func displayName(for entry: ScheduleEntry) -> String {
        let trimmed = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let time = String(format: "%02d:%02d", entry.hour, entry.minute)
        return entry.action.usesValue ? "\(entry.action.title) \(entry.value) at \(time)" : "\(entry.action.title) at \(time)"
    }
}
