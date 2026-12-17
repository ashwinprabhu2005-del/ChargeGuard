import SwiftUI
import ChargeGuardShared

/// Temporarily stop charging (30 min … 24 h) without touching the limit, or resume.
struct ChargeControlPauseCard: View {
    let model: AppModel

    /// Durations offered in the menu (minutes). The helper accepts 1…1440.
    static let durations: [(title: String, minutes: Int)] = [
        ("30 minutes", 30), ("1 hour", 60), ("2 hours", 120), ("4 hours", 240),
    ]
    static let untilResumedMinutes = 24 * 60

    private var pausedUntil: Date? {
        guard let until = model.helperStatus?.state.pauseChargingUntil, until > Date() else { return nil }
        return until
    }

    private var controlUsable: Bool { model.isHelperReady && model.config.controlEnabled }
    /// Without a charging key the only way to stop a charge is to cut the adapter.
    private var pausesOnBattery: Bool { model.capabilities.limitsViaAdapter }

    var body: some View {
        CGCard {
            SettingRow("Pause Charging", symbol: pausedUntil == nil ? "pause.circle" : "pause.circle.fill",
                       subtitle: subtitle) {
                HStack(spacing: 8) {
                    if pausedUntil != nil {
                        Button {
                            model.perform(.resumeCharging)
                        } label: {
                            Label("Resume", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    pauseMenu
                }
                .disabled(!controlUsable)
            }
        }
    }

    private var pauseMenu: some View {
        Menu {
            ForEach(Self.durations, id: \.minutes) { d in
                Button(d.title) { model.perform(.pauseCharging, value: d.minutes) }
            }
            Divider()
            Button("Until resumed (up to 24 hours)") {
                model.perform(.pauseCharging, value: Self.untilResumedMinutes)
            }
        } label: {
            Label(pausedUntil == nil ? "Pause for…" : "Change…", systemImage: "pause.fill")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .fixedSize()
    }

    private var subtitle: String {
        if let until = pausedUntil {
            let time = until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated,
                                       time: .shortened)
            return "Charging is paused until \(time). "
                + (pausesOnBattery ? "Your Mac runs on its battery meanwhile." : "Your Mac keeps running on adapter power meanwhile.")
        }
        if !model.config.controlEnabled { return "Available while charge control is on." }
        return "Stop charging for a while without changing your limit. "
            + (pausesOnBattery ? "On this Mac that means running on battery power meanwhile." : "The Mac keeps running on adapter power.")
    }
}
