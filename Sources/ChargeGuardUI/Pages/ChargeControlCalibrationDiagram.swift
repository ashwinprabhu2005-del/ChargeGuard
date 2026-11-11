import AppKit
import SwiftUI
import ChargeGuardShared

/// The five calibration steps as battery glyphs joined by arrows. When a calibration is
/// running, finished steps get a check mark, the current one is highlighted, and the
/// rest are dimmed.
struct ChargeControlCalibrationDiagram: View {
    /// Current step, or nil when calibration is not running.
    let activeStep: CalibrationStep?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(CalibrationStep.allCases, id: \.self) { step in
                ChargeControlCalibrationStepView(step: step, phase: phase(of: step))
                if step.next != nil {
                    Image(systemName: "arrow.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(arrowDone(after: step) ? AnyShapeStyle(Color.green) : AnyShapeStyle(.tertiary))
                        // Level with the centre of the 54 pt glyph circle.
                        .frame(height: 54)
                        .padding(.horizontal, 2)
                        .accessibilityHidden(true)
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: activeStep)
    }

    private func phase(of step: CalibrationStep) -> ChargeControlCalibrationStepView.Phase {
        guard let active = activeStep else { return .idle }
        if step.index < active.index { return .done }
        if step == active { return .current }
        return .upcoming
    }

    private func arrowDone(after step: CalibrationStep) -> Bool {
        guard let active = activeStep else { return false }
        return step.index < active.index
    }
}

struct ChargeControlCalibrationStepView: View {
    enum Phase { case idle, done, current, upcoming }
    let step: CalibrationStep
    let phase: Phase

    private var glyph: (battery: String, badge: String, tint: Color) {
        switch step {
        case .chargeToFull, .rechargeToFull: return ("battery.100percent", "bolt.fill", CGTheme.charging)
        case .dischargeToLow: return ("battery.25percent", "arrow.down", CGTheme.discharging)
        case .holdAtFull: return ("battery.100percent", "clock.fill", CGTheme.paused)
        case .dischargeToLimit: return ("battery.75percent", "arrow.down", CGTheme.discharging)
        }
    }

    private var tint: Color {
        switch phase {
        case .idle, .current: return glyph.tint
        case .done: return CGTheme.charging
        case .upcoming: return .secondary
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: glyph.battery)
                    .font(.system(size: 22, weight: .regular))
                    .foregroundStyle(phase == .upcoming ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .frame(width: 54, height: 54)
                    .background(Circle().fill(tint.opacity(phase == .current ? 0.22 : 0.12)))
                    .overlay(Circle().strokeBorder(tint, lineWidth: phase == .current ? 2 : 0))
                Image(systemName: phase == .done ? "checkmark" : glyph.badge)
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(tint))
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .offset(x: 3, y: 3)
            }
            VStack(spacing: 2) {
                Text("Step \(step.index)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(phase == .current ? AnyShapeStyle(tint) : AnyShapeStyle(.secondary))
                Text(step.title)
                    .font(.caption.weight(phase == .current ? .semibold : .regular))
                    .foregroundStyle(phase == .upcoming ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity)
        .opacity(phase == .upcoming ? 0.7 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(step.index): \(step.title)\(accessibilityPhase)")
    }

    private var accessibilityPhase: String {
        switch phase {
        case .idle, .upcoming: return ""
        case .done: return ", done"
        case .current: return ", in progress"
        }
    }
}

/// Rough overall progress (0…1) of a running calibration, for the progress bar. Each
/// step counts for one fifth; within a step, progress is estimated from the battery
/// level (charge/discharge steps) or the elapsed hold time.
enum ChargeControlCalibrationProgress {
    static func fraction(step: CalibrationStep, percent: Int, limit: Int, holdStartedAt: Date?,
                         now: Date = Date()) -> Double {
        let p = Double(percent)
        let low = Double(CGConstants.calibrationLowPercent)
        let within: Double
        switch step {
        case .chargeToFull:
            within = p / 100
        case .dischargeToLow:
            within = (100 - p) / (100 - low)
        case .rechargeToFull:
            within = (p - low) / (100 - low)
        case .holdAtFull:
            within = holdStartedAt.map { now.timeIntervalSince($0) / CGConstants.calibrationHoldSeconds } ?? 0
        case .dischargeToLimit:
            let target = Double(max(limit, CGConstants.dischargeFloorPercent))
            within = target >= 100 ? 1 : (100 - p) / (100 - target)
        }
        let clamped = min(max(within, 0), 1)
        return (Double(step.index - 1) + clamped) / Double(CalibrationStep.allCases.count)
    }
}
