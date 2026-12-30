import SwiftUI
import ChargeGuardShared

// Compact controls used by the menu bar popover. They are smaller than the page-level
// components (PillButton etc.) so the whole control center fits ~420 pt.

/// "Limit: 80%" capsule. Highlights while the slider is being dragged.
struct PopoverLimitPill: View {
    let value: Int
    let isEditing: Bool
    let isEnabled: Bool

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "battery.75percent")
                .font(.system(size: 12, weight: .semibold))
            Text(value >= 100 ? "No Limit" : "Limit: \(value)%")
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText(value: Double(value)))
        }
        .foregroundStyle(isEnabled ? Color.accentColor : Color.secondary)
        .padding(.horizontal, 11)
        .frame(height: 28)
        .background(
            Capsule().fill((isEnabled ? Color.accentColor : Color.secondary).opacity(isEditing ? 0.26 : 0.14))
        )
        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(isEditing ? 0.55 : 0), lineWidth: 1))
        .animation(.snappy(duration: 0.15), value: value)
        .animation(.easeOut(duration: 0.15), value: isEditing)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(value >= 100 ? "No charge limit" : "Charge limit \(value) percent")
    }
}

/// Start/stop capsule for Top Up and Discharge. Filled with its tint while running.
struct PopoverActionPill: View {
    let title: String
    let activeTitle: String
    let symbol: String
    let tint: Color
    let isActive: Bool
    let isEnabled: Bool
    let help: String
    let action: () -> Void

    @State private var hovering = false
    private let pillShape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text(isActive ? activeTitle : title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Image(systemName: isActive ? "stop.circle.fill" : symbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isActive ? Color.white : tint)
            }
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .padding(.leading, 10)
            .padding(.trailing, 7)
            .frame(height: 28)
            .background(
                pillShape.fill(isActive ? AnyShapeStyle(tint.gradient) : AnyShapeStyle(Color.primary.opacity(hovering ? 0.13 : 0.08)))
            )
            .contentShape(pillShape)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 }
        .help(help)
        .animation(.easeOut(duration: 0.15), value: isActive)
    }
}

/// Circular icon-only button (dashboard, settings, quit…).
struct PopoverIconButton: View {
    let symbol: String
    let help: String
    var size: CGFloat = 28
    var tint: Color = .primary
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.primary.opacity(hovering ? 0.14 : 0.08)))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Preset chip ("80%").
struct PopoverPresetChip: View {
    let value: Int
    let isSelected: Bool
    let isEnabled: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("\(value)%")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isSelected ? Color.white : Color.primary.opacity(0.85))
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? AnyShapeStyle(Color.accentColor.gradient)
                                         : AnyShapeStyle(Color.primary.opacity(hovering ? 0.12 : 0.065)))
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { hovering = $0 }
        .accessibilityLabel("Set limit to \(value) percent")
    }
}

/// One figure in the battery details row: icon + value over a caption.
struct PopoverMetric: View {
    let symbol: String
    let value: String
    let caption: String
    var tint: Color = .secondary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 13)
                Text(value)
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(height: 16)
            }
            Text(caption)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, 17)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Inline notice with an optional action; used for helper / conflict / error states.
struct ShellBanner: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    var actionTitle: String? = nil
    var actionDisabled: Bool = false
    var action: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Text(message)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .tint(tint)
                    .disabled(actionDisabled)
                    .padding(.top, 1)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(Color.primary.opacity(0.08)))
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.12))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.25), lineWidth: 1)
        )
    }
}

/// One-line notice with an optional small action and a dismiss button.
struct ShellCompactNote: View {
    let symbol: String
    let tint: Color
    let text: String
    var actionTitle: String? = nil
    var actionHelp: String = ""
    var action: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .controlSize(.mini)
                    .help(actionHelp)
            }
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Hide this note")
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(tint.opacity(0.08)))
    }
}

/// Small status dot with a soft halo.
struct ShellModeDot: View {
    let color: Color
    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 8, height: 8)
            .background(Circle().fill(color.opacity(0.25)).frame(width: 14, height: 14))
            .frame(width: 14, height: 14)
    }
}
