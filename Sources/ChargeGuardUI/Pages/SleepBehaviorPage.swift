import SwiftUI
import ChargeGuardShared

/// What happens to charging when the Mac sleeps, plus the advanced "stay awake while…"
/// switches and the MagSafe LED sleep option.
public struct SleepBehaviorPage: View {
    @Bindable var model: AppModel
    @State private var showAdvanced = false

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        PageScaffold {
            CGPageHeader("Sleep Behavior",
                         subtitle: "Decide how charging behaves while your Mac is asleep.",
                         symbol: SidebarPage.sleepBehavior.symbol)
            HelperRequiredBanner(model: model)

            CGSection("When the Mac Sleeps", symbol: "moon.zzz") {
                CGCard {
                    SleepBehaviorPicker(selection: model.chargeConfigBinding(\.sleepBehavior))
                        .disabled(!model.isHelperReady)
                    CGNoteBox(model.config.sleepBehavior.explanation, symbol: "info.circle")
                        .animation(.smooth(duration: 0.2), value: model.config.sleepBehavior)
                }
            }

            if let reason = SleepAwakeReason.current(model) {
                CGNoteBox(reason, title: "Your Mac is being kept awake", symbol: "cup.and.saucer.fill", tint: .orange)
            }

            // The disclosure stays usable without the helper so the options can be read.
            VStack(alignment: .leading, spacing: 12) {
                SleepAdvancedDisclosure(isExpanded: $showAdvanced)
                if showAdvanced {
                    SleepAdvancedCard(model: model)
                        .disabled(!model.isHelperReady)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .animation(.smooth(duration: 0.25), value: showAdvanced)
    }
}

// MARK: - Picker

/// The three sleep behaviours as selectable tiles (icon, title, one-line summary).
struct SleepBehaviorPicker: View {
    @Binding var selection: SleepBehavior

    var body: some View {
        CGAdaptiveGrid(minColumnWidth: 140, maxColumns: 3, spacing: 12, balanced: true) {
            ForEach(SleepBehavior.allCases) { behavior in
                SleepBehaviorTile(behavior: behavior, selected: behavior == selection) {
                    selection = behavior
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sleep behavior")
    }
}

struct SleepBehaviorTile: View {
    let behavior: SleepBehavior
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    Image(systemName: behavior.sleepPageSymbol)
                        .font(.title3.weight(.medium))
                        .foregroundStyle(selected ? Color.white : Color.accentColor)
                        .frame(width: 36, height: 36)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? Color.accentColor : Color.accentColor.opacity(0.13)))
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(behavior.title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(behavior.sleepPageSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(hovering ? 0.07 : 0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(behavior.explanation)
    }
}

fileprivate extension SleepBehavior {
    var sleepPageSymbol: String {
        switch self {
        case .continueAsBefore: return "moon.zzz"
        case .stopChargingBeforeSleep: return "bolt.slash"
        case .preventSleepUntilLimit: return "cup.and.saucer"
        }
    }

    var sleepPageSummary: String {
        switch self {
        case .continueAsBefore: return "Simplest. Can charge past the limit while asleep."
        case .stopChargingBeforeSleep: return "The limit is never passed during sleep."
        case .preventSleepUntilLimit: return "Most precise. Idle sleep waits for the limit."
        }
    }
}

// MARK: - Awake reason

/// Explains why the helper currently holds a "prevent idle sleep" assertion.
enum SleepAwakeReason {
    @MainActor
    static func current(_ model: AppModel) -> String? {
        guard let status = model.helperStatus, status.sleepPrevented else { return nil }
        let why: String
        switch status.mode {
        case .discharging: why = "while it discharges to the limit"
        case .calibrating: why = "while calibration runs"
        case .topUp: why = "while it tops up to 100%"
        case .charging: why = "until it reaches the charge limit"
        default: why = "for a charging task"
        }
        return "ChargeGuard prevents idle sleep \(why). It sleeps normally afterwards, and closing the lid still sleeps it right away."
    }
}

// MARK: - Advanced

struct SleepAdvancedDisclosure: View {
    @Binding var isExpanded: Bool

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(isExpanded ? "Hide Advanced Settings" : "Show Advanced Settings")
                    .font(.callout.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.bold))
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .foregroundStyle(.tint)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

struct SleepAdvancedCard: View {
    @Bindable var model: AppModel

    private var ledControllable: Bool { model.capabilities.hasMagSafeLED && model.config.ledMode != .system }

    private var ledSubtitle: String {
        if !model.capabilities.hasMagSafeLED { return "This Mac has no MagSafe charging light." }
        if model.config.ledMode == .system {
            return "Available when ChargeGuard manages the MagSafe light (Other › MagSafe LED)."
        }
        return "Darkens the charging light while the Mac sleeps — nice in a bedroom."
    }

    var body: some View {
        CGCard {
            CGCardHeader("Keep the Mac Awake", symbol: "cup.and.saucer")
            ToggleRow("Prevent sleep during discharge", symbol: "minus.circle",
                      subtitle: "Recommended. Otherwise the discharge pauses whenever the Mac sleeps and continues after it wakes.",
                      isOn: model.chargeConfigBinding(\.preventSleepDuringDischarge))
            CGRowDivider(inset: 34)
            ToggleRow("Prevent sleep during calibration", symbol: "gauge.with.dots.needle.33percent",
                      subtitle: "Recommended. Keeps the calibration cycle from stalling while the Mac sleeps.",
                      isOn: model.chargeConfigBinding(\.preventSleepDuringCalibration))
            CGRowDivider(inset: 34)
            ToggleRow("Prevent sleep during Top Up", symbol: "plus.circle",
                      subtitle: "Stays awake until the battery is full, so a Top Up finishes before you leave.",
                      isOn: model.chargeConfigBinding(\.preventSleepDuringTopUp))

            CGRowDivider()

            CGCardHeader("MagSafe Light", symbol: "lightbulb")
            ToggleRow("Turn off MagSafe LED while sleeping", symbol: "moon",
                      subtitle: ledSubtitle,
                      isOn: model.chargeConfigBinding(\.ledOffWhileSleeping),
                      disabled: !ledControllable)

            CGNoteBox("Closing the lid always puts the Mac to sleep. These options only prevent idle sleep — the kind that starts after a period of inactivity.",
                      symbol: "laptopcomputer")
        }
    }
}
