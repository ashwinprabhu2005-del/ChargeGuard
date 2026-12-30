import SwiftUI
import ChargeGuardShared

/// Calibration routine: step diagram, live progress while running, start/cancel with
/// confirmation, and the date of the last completed calibration.
struct ChargeControlCalibrationCard: View {
    let model: AppModel
    @State private var confirmStart = false
    @State private var confirmCancel = false

    private var calibration: CalibrationState? { model.helperStatus?.state.calibration }
    private var lastDate: Date? { model.helperStatus?.state.lastCalibrationDate }

    private var supported: Bool {
        model.capabilities.supportsDischarge && model.capabilities.supportsChargeLimit
    }

    private var canStart: Bool {
        model.isHelperReady && model.config.controlEnabled && supported
    }

    var body: some View {
        CGCard {
            Text("Runs one full charge cycle so the battery's fuel gauge re-learns its real capacity. Worth doing every few months, or when the percentage seems to jump around.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ChargeControlCalibrationDiagram(activeStep: calibration?.step)
                .padding(.vertical, 4)

            if let calibration {
                progress(calibration)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if !supported {
                CGNoteBox("Calibration needs both charge-limit and adapter control, which this Mac's firmware does not offer.",
                          symbol: "exclamationmark.triangle", tint: .orange)
            }

            CGRowDivider()

            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: "calendar")
                        .foregroundStyle(.secondary)
                    Text("Last Calibration:").foregroundStyle(.secondary)
                    Text(lastDate.map { $0.formatted(date: .abbreviated, time: .omitted) } ?? "–")
                        .fontWeight(.medium)
                }
                .font(.callout)
                Spacer(minLength: 8)
                if calibration != nil {
                    Button(role: .destructive) { confirmCancel = true } label: {
                        Label("Cancel Calibration", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!model.isHelperReady)
                } else {
                    Button { confirmStart = true } label: {
                        Label("Start Calibration", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canStart)
                }
            }
        }
        .animation(.smooth(duration: 0.3), value: calibration?.step)
        .alert("Start calibration?", isPresented: $confirmStart) {
            Button("Start Calibration") { model.perform(.startCalibration) }
            Button("Not Now", role: .cancel) {}
        } message: {
            Text(startMessage)
        }
        .alert("Cancel calibration?", isPresented: $confirmCancel) {
            Button("Cancel Calibration", role: .destructive) { model.perform(.cancelCalibration) }
            Button("Keep Running", role: .cancel) {}
        } message: {
            Text("The battery returns to your normal charge limit. Progress so far is lost; you can start again later.")
        }
    }

    private var startMessage: String {
        let awake = model.config.preventSleepDuringCalibration
            ? " ChargeGuard keeps the Mac from idle-sleeping while it runs."
            : ""
        return "Your Mac charges to 100%, discharges to \(CGConstants.calibrationLowPercent)%, charges to 100% again, holds there for an hour and then discharges to your limit. This usually takes several hours (often 6–10).\n\nKeep the power adapter connected and the lid open the whole time.\(awake) You can cancel at any time."
    }

    private func progress(_ cal: CalibrationState) -> some View {
        let fraction = ChargeControlCalibrationProgress.fraction(
            step: cal.step,
            percent: model.battery.reading.effectivePercent(useHardware: model.config.useHardwarePercentage),
            limit: model.config.chargeLimit,
            holdStartedAt: cal.holdStartedAt)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("Step \(cal.step.index) of \(CalibrationStep.allCases.count) · \(cal.step.title)")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Text("\(Int((fraction * 100).rounded()))%")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            CGProgressBar(value: fraction, tint: CGTheme.color(for: .calibrating))
            HStack(spacing: 6) {
                if let message = model.helperStatus?.statusMessage, !message.isEmpty {
                    Text(message)
                    Text("·")
                }
                Text("started \(cal.startedAt.formatted(date: .abbreviated, time: .shortened))")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if cal.step == .holdAtFull, let hold = cal.holdStartedAt {
                Text("Holding at full until \(hold.addingTimeInterval(CGConstants.calibrationHoldSeconds).formatted(date: .omitted, time: .shortened)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(CGTheme.color(for: .calibrating).opacity(0.08)))
    }
}
