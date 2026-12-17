import Foundation
import ChargeGuardShared

// Bypass: macOS's own Charge Limit (System Settings › Battery) holds the battery at
// ChargeGuard's limit, so the Mac keeps running on the adapter while the battery rests.
//
// The root helper does everything (it sets macOS's limit, checks that macOS enforces it, lifts
// it for Top Up and calibration, and puts the user's own setting back); the app only edits the
// switch and shows what the helper reports.
extension AppModel {
    /// The helper's view of macOS's Charge Limit (nil from a helper older than 1.3.0).
    var macOSLimit: MacOSLimitStatus? { helperStatus?.macOSLimit }

    /// Bypass is what holds the limit on this Mac. ChargeGuard then never switches the Mac to
    /// battery power by itself, so automatic discharge, sailing and heat protection don't act.
    var bypassInForce: Bool { capabilities.limitsViaAdapter && config.bypassActive }

    /// macOS is charging to full over the limit to recalibrate the battery (helper 1.3.6+).
    var macOSChargingToFull: Bool { helperStatus?.reading?.macOSChargingToFull == true }

    /// Whether Bypass can be turned on: firmware without a charging key (where the limit is
    /// otherwise held by cutting the adapter), a macOS Charge Limit the helper can drive, and a
    /// helper that knows about it.
    var bypassAvailable: Bool {
        capabilities.limitsViaAdapter && helperConnection == .connected && macOSLimit?.supported == true
    }

    /// Why Bypass can't be turned on right now (nil when it can).
    var bypassUnavailableReason: String? {
        if bypassAvailable { return nil }
        switch helperConnection {
        case .outdated: return "Update the helper in Settings to use Bypass."
        case .connected: break
        default: return "Connect the helper to use Bypass."
        }
        guard let limit = macOSLimit else { return "Update the helper in Settings to use Bypass." }
        if !limit.supported {
            return "macOS's Charge Limit isn't available on this Mac (it needs macOS 26.4 or later), so the limit is held by switching to battery power instead."
        }
        return nil
    }

    func setBypass(_ on: Bool) {
        updateConfig { $0.bypassMode = on }
    }

    func setSkipMacOSFullCharges(_ on: Bool) {
        updateConfig { $0.skipMacOSFullCharges = on }
    }
}
