import SwiftUI
import ChargeGuardShared

// CONTRACT FILE — shared UI kit used by every page. Signatures are frozen; the Pages-A
// agent owns the styling internals and may polish them. Visual language: dark, soft,
// rounded "cards" (corner radius 22) with subtle strokes, SF Symbols, generous spacing —
// a clean macOS-native look.

public enum CGTheme {
    public static let cornerRadius: CGFloat = 22
    public static let rowSpacing: CGFloat = 14
    public static let pagePadding: CGFloat = 28
    public static let accent = Color.accentColor
    public static let charging = Color.green
    public static let discharging = Color.orange
    public static let paused = Color.blue
    public static let heat = Color.red

    public static func color(for mode: ControlMode) -> Color {
        switch mode {
        case .charging, .topUp, .full: return charging
        case .discharging, .lowering, .weakAdapter: return discharging
        case .limitReached, .resting, .sailing, .paused: return paused
        case .heatProtection: return heat
        case .calibrating: return .purple
        case .disabled, .unsupported, .onBattery: return .secondary
        }
    }

    public static func symbol(for mode: ControlMode) -> String {
        switch mode {
        case .charging, .topUp: return "bolt.fill"
        case .full: return "checkmark"
        case .discharging: return "minus"
        case .lowering: return "arrow.down"
        case .weakAdapter: return "exclamationmark.triangle.fill"
        case .limitReached, .resting, .paused: return "pause.fill"
        case .sailing: return "sailboat.fill"
        case .heatProtection: return "flame.fill"
        case .calibrating: return "slider.horizontal.3"
        case .disabled: return "power"
        case .unsupported: return "exclamationmark.triangle"
        case .onBattery: return "battery.75percent"
        }
    }
}

/// Rounded card container.
public struct CGCard<Content: View>: View {
    let padding: CGFloat
    let content: Content
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.cgCardFillsHeight) private var fillsHeight
    public init(padding: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: CGTheme.cornerRadius, style: .continuous)
        let dark = colorScheme == .dark
        VStack(alignment: .leading, spacing: CGTheme.rowSpacing) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
            .background(
                // Dark: a faint lift off the window background. Light: white "paper" with
                // a soft shadow so cards read as surfaces on the grey window background.
                shape.fill(dark ? Color.white.opacity(0.055) : Color.white.opacity(0.92))
                    .shadow(color: .black.opacity(dark ? 0 : 0.05), radius: 6, y: 2)
            )
            .overlay(shape.strokeBorder(dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07), lineWidth: 1))
    }
}

/// Small "?" button that shows an explanation in a popover.
public struct HelpButton: View {
    let text: String
    /// What the help is about ("Charge Limit"); read by VoiceOver as "About Charge Limit".
    let context: String?
    @State private var shown = false
    public init(_ text: String) { self.text = text; self.context = nil }
    public init(_ text: String, context: String) { self.text = text; self.context = context }
    public var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "questionmark.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(text)
        .accessibilityLabel(context.map { "About \($0)" } ?? "Help")
        .popover(isPresented: $shown, arrowEdge: .bottom) {
            Text(text).font(.callout).padding(14).frame(width: 300, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Section header like "⚡︎ Quick Action" above a card.
public struct SectionHeader: View {
    let title: String
    let symbol: String?
    let help: String?
    public init(_ title: String, symbol: String? = nil, help: String? = nil) {
        self.title = title
        self.symbol = symbol
        self.help = help
    }
    public var body: some View {
        HStack(spacing: 10) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.title3.weight(.medium))
                    .foregroundStyle(.tint)
                    .frame(width: 26)
            }
            Text(title).font(.title3.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let help { HelpButton(help, context: title) }
            Spacer(minLength: 0)
        }
    }
}

/// One settings row: icon + title (+ help) on the left, control on the right,
/// optional subtitle underneath.
public struct SettingRow<Trailing: View>: View {
    let symbol: String?
    let title: String
    let subtitle: String?
    let help: String?
    let trailing: Trailing
    public init(_ title: String, symbol: String? = nil, subtitle: String? = nil, help: String? = nil,
                @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        self.help = help
        self.trailing = trailing()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if let symbol {
                    Image(systemName: symbol).font(.body).frame(width: 24).foregroundStyle(.secondary)
                }
                Text(title).font(.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let help { HelpButton(help, context: title) }
                Spacer(minLength: 12)
                trailing
            }
            if let subtitle {
                Text(subtitle).font(.callout).foregroundStyle(.secondary)
                    .padding(.leading, symbol == nil ? 0 : 34)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Toggle row convenience.
public struct ToggleRow: View {
    let title: String
    let symbol: String?
    let subtitle: String?
    let help: String?
    @Binding var isOn: Bool
    let disabled: Bool
    public init(_ title: String, symbol: String? = nil, subtitle: String? = nil, help: String? = nil,
                isOn: Binding<Bool>, disabled: Bool = false) {
        self.title = title
        self.symbol = symbol
        self.subtitle = subtitle
        self.help = help
        self._isOn = isOn
        self.disabled = disabled
    }
    public var body: some View {
        SettingRow(title, symbol: symbol, subtitle: subtitle, help: help) {
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden().disabled(disabled)
                .accessibilityLabel(title)
        }
    }
}

/// Capsule button used in the popover and quick actions ("Discharge ⊖", "Top Up ⊕").
public struct PillButton: View {
    let title: String
    let symbol: String?
    let role: ButtonRole?
    let isActive: Bool
    let action: () -> Void
    public init(_ title: String, symbol: String? = nil, role: ButtonRole? = nil, isActive: Bool = false,
                action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.role = role
        self.isActive = isActive
        self.action = action
    }
    public var body: some View {
        Button(role: role, action: action) {
            CGPillLabel(title: title, symbol: symbol, destructive: role == .destructive, isActive: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

/// Visual body of `PillButton` (separate so it can track hover and enabled state).
private struct CGPillLabel: View {
    let title: String
    let symbol: String?
    let destructive: Bool
    let isActive: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.body.weight(.medium))
                .lineLimit(1)
                .fixedSize()
            if let symbol { Image(systemName: symbol).font(.title3) }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .foregroundStyle(destructive ? Color.red : (isActive ? Color.white : Color.primary))
        .background(Capsule().fill(isActive ? Color.accentColor : Color.primary.opacity(hovering ? 0.13 : 0.09)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(isActive ? 0 : 0.08)))
        .contentShape(Capsule())
        .opacity(isEnabled ? 1 : 0.45)
        .onHover { hovering = $0 && isEnabled }
        .animation(.easeOut(duration: 0.15), value: isActive)
    }
}

/// Wide rounded button used in Settings > Quick Action grid.
public struct WideButton: View {
    let title: String
    let role: ButtonRole?
    let action: () -> Void
    public init(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }
    public var body: some View {
        Button(role: role, action: action) {
            CGWideLabel(title: title, destructive: role == .destructive)
        }
        .buttonStyle(.plain)
    }
}

/// Visual body of `WideButton`.
private struct CGWideLabel: View {
    let title: String
    let destructive: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    var body: some View {
        Text(title).font(.body.weight(.medium))
            .frame(maxWidth: .infinity).padding(.vertical, 10)
            .foregroundStyle(destructive ? Color.red : Color.primary)
            .background(Capsule().fill(destructive ? Color.red.opacity(hovering ? 0.16 : 0.1)
                                       : Color.primary.opacity(hovering ? 0.13 : 0.09)))
            .contentShape(Capsule())
            .opacity(isEnabled ? 1 : 0.45)
            .onHover { hovering = $0 && isEnabled }
    }
}

/// Scrollable page scaffold with consistent padding.
public struct PageScaffold<Content: View>: View {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) { content }
                .padding(CGTheme.pagePadding)
                // Keep line lengths comfortable on very wide windows.
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

/// Banner shown on pages whose features need the helper.
public struct HelperRequiredBanner: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }

    private var headline: String {
        switch model.helperConnection {
        case .error: return "Helper not reachable"
        case .unknown: return "Connecting to the helper…"
        default: return "Helper not installed"
        }
    }

    private var detail: String {
        switch model.helperConnection {
        case .error(let message):
            return message.isEmpty ? "The background helper did not respond. Reinstalling it usually fixes this." : message
        case .unknown:
            return "Checking whether the background helper is running."
        default:
            return "Charge control needs a small background helper with administrator rights."
        }
    }

    public var body: some View {
        if !model.isHelperReady {
            CGCard {
                HStack(spacing: 14) {
                    Image(systemName: "lock.shield")
                        .font(.title2)
                        .foregroundStyle(.orange)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.orange.opacity(0.14)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headline).font(.body.weight(.semibold))
                        Text(detail)
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if model.helperConnection == .unknown {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(model.helperOperationInProgress ? "Installing…" : "Install Helper") {
                            Task { await model.installHelper() }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.helperOperationInProgress)
                    }
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: CGTheme.cornerRadius, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.3), lineWidth: 1)
            )
        }
    }
}

/// Simple big-number stat tile for the dashboard.
public struct StatTile: View {
    let title: String
    let value: String
    let symbol: String
    let tint: Color
    let footnote: String?
    public init(_ title: String, value: String, symbol: String, tint: Color = .accentColor, footnote: String? = nil) {
        self.title = title
        self.value = value
        self.symbol = symbol
        self.tint = tint
        self.footnote = footnote
    }
    public var body: some View {
        CGCard(padding: 14) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(tint)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(tint.opacity(0.14)))
                Text(title).font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(value)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if let footnote {
                    Text(footnote).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
