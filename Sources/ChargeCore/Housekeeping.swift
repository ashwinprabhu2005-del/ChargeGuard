import Foundation
import ChargeGuardShared

/// State maintenance that runs at the start of every evaluation, before the priority rules,
/// whatever mode the controller ends up in.
enum Housekeeping {
    /// A pause never lasts longer than this, even if the clock jumps backwards or a
    /// persisted state file holds a far-future date.
    static let maximumPause: TimeInterval = 24 * 60 * 60

    static func run(_ ctx: EvaluationContext, state: inout ControllerState, events: inout [ControlEvent]) {
        enforceExclusiveActivities(&state)
        expirePause(ctx, state: &state, events: &events)
        endTopUpOnUnplug(ctx, state: &state, events: &events)
        releaseDischargeSuppression(ctx, state: &state)
        BypassRest.update(ctx, state: &state)
        AdapterShortfallRule.update(ctx, state: &state)
        if !state.dischargeActive && state.calibration == nil { state.progressWatch = nil }
    }

    /// Calibration, Top Up and discharge are mutually exclusive. Commands keep it that way;
    /// this repairs an inconsistent persisted state with the same priority `evaluate` uses
    /// (calibration > Top Up > discharge) so a stale flag cannot spring back to life later.
    private static func enforceExclusiveActivities(_ state: inout ControllerState) {
        if state.calibration != nil {
            state.topUpActive = false
            state.dischargeActive = false
        } else if state.topUpActive {
            state.dischargeActive = false
        }
        if !state.dischargeActive { state.dischargeIsAutomatic = false }
    }

    private static func expirePause(_ ctx: EvaluationContext, state: inout ControllerState,
                                    events: inout [ControlEvent]) {
        guard let until = state.pauseChargingUntil else { return }
        if until <= ctx.now {
            state.pauseChargingUntil = nil
            events.append(.pauseEnded)
        } else if until.timeIntervalSince(ctx.now) > maximumPause {
            state.pauseChargingUntil = ctx.now.addingTimeInterval(maximumPause)
        }
    }

    /// Top Up lasts until the adapter is unplugged, not until 100%: ending at 100% would let
    /// automatic discharge drain the battery right back to the limit.
    private static func endTopUpOnUnplug(_ ctx: EvaluationContext, state: inout ControllerState,
                                         events: inout [ControlEvent]) {
        guard state.topUpActive, ctx.didUnplug else { return }
        state.topUpActive = false
        events.append(.topUpFinished)
    }

    /// After the user stops a discharge, automatic discharge stays off until the situation
    /// changes in a way the user would recognise as "starting over".
    private static func releaseDischargeSuppression(_ ctx: EvaluationContext, state: inout ControllerState) {
        guard state.automaticDischargeSuppressed else { return }
        let release = !ctx.config.controlEnabled
            || !ctx.config.automaticDischarge
            || ctx.percent < ctx.automaticDischargeThreshold
            || ctx.plugStateChanged
            || ctx.limitChanged
        if release { state.automaticDischargeSuppressed = false }
    }
}
