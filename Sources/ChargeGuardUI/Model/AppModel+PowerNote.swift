import Foundation
import ChargeGuardShared

/// A short note under the status line for the two situations where what the Mac shows, or what
/// the battery does, is easy to misread. Pure, so it can be tested.
///
/// - macOS draws a charging bolt (and its Settings page words a sub-80% limit as "Charged to 0%
///   Limit") while its own Charge Limit holds the battery, although nothing is charging.
/// - An adapter weaker than what the Mac uses makes the battery help, whatever the limit says: the
///   Mac then draws on the battery even while "resting" at the limit. Only a stronger adapter helps.
///   (The helper calls this "weak adapter" once it lasts; the note also covers shorter spells that
///   the adapter's rating explains.)
/// - After its recalibration charge macOS keeps ignoring the limit until it looks again, which it
///   does when a charger connects or disconnects, or only every 12 hours or so (seen 2026-11-30:
///   hours at full, released the moment the charger was unplugged).
public struct PowerNote: Equatable {
    public enum Kind: Equatable {
        /// Explains macOS's own display; nothing is wrong.
        case macOSBolt
        /// The battery is helping an adapter that can't keep up; worth the user's attention.
        case weakAdapter
        /// macOS's full charge is done but not ended: how to make macOS look again.
        case fullChargeWaiting
    }

    public var kind: Kind
    public var text: String

    /// Battery power (W, negative = discharging) at or below which the battery counts as helping the adapter.
    public static let helpingBelowW = -1.0
    /// Battery power (W) within which the battery counts as at rest.
    public static let restWithinW = 1.0

    /// - Parameter macOSHoldsLimit: Bypass is on and macOS lists the limit as enforced.
    /// - Parameter macOSChargingToFull: macOS's recalibration charge is in progress or not yet ended.
    public static func make(battery b: BatterySnapshot, mode: ControlMode, macOSHoldsLimit: Bool,
                            macOSChargingToFull: Bool = false) -> PowerNote? {
        // While macOS or ChargeGuard runs the Mac on the battery on purpose, the adapter isn't to blame.
        guard b.hasBattery, mode != .lowering, mode != .discharging else { return nil }
        if mode == .weakAdapter {
            let use = b.systemPowerW.map { "The Mac is using \(Int($0.rounded())) W right now. " } ?? ""
            return PowerNote(kind: .weakAdapter,
                             text: use + "A stronger charger (or cable) keeps the battery at rest.")
        }
        guard b.externalConnected else { return nil }
        if b.batteryPowerW <= helpingBelowW, let watts = b.adapter?.watts, let system = b.systemPowerW,
           system > Double(watts) + 1 {
            return PowerNote(kind: .weakAdapter,
                             text: "The \(watts) W adapter can't keep up with what the Mac uses right now " +
                                 "(\(Int(system.rounded())) W), so the battery is helping. " +
                                 "A stronger adapter keeps it fully at rest.")
        }
        if macOSChargingToFull, mode == .full, !b.isCharging {
            return PowerNote(kind: .fullChargeWaiting,
                             text: "Still like this after a few hours? Unplug the charger for 10 seconds and plug it " +
                                 "back in. That makes macOS check again, and it ends the full charge once the " +
                                 "battery has been re-measured.")
        }
        let holding = mode == .limitReached || mode == .resting
        if macOSHoldsLimit, holding, !b.isCharging, abs(b.batteryPowerW) < restWithinW {
            return PowerNote(kind: .macOSBolt,
                             text: "macOS may still show a bolt or “Charging” here. " +
                                 "The battery itself is at rest: nothing flows in or out.")
        }
        return nil
    }
}

extension AppModel {
    /// See `PowerNote`.
    var powerNote: PowerNote? {
        PowerNote.make(battery: battery, mode: mode, macOSHoldsLimit: config.bypassActive && macOSLimit?.verified == true,
                       macOSChargingToFull: bypassInForce && macOSChargingToFull)
    }
}
