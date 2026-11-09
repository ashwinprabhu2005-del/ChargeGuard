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
        case .discharging: return discharging
        case .limitReached, .sailing, .paused: return paused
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
        case .limitReached, .paused: return "pause.fill"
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
    public init(padding: CGFloat = 18, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    public var body: some View {
        VStack(alignment: .leading, spacing: CGTheme.rowSpacing) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: CGTheme.cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                RoundedRectangle(cornerRadius: CGTheme.cornerRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }
}

/// Small "?" button that shows an explanation in a popover.
public struct HelpButton: View {
    let text: String
    @State private var shown = false
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Button { shown.toggle() } label: {
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help(text)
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
            if let symbol { Image(systemName: symbol).font(.title3).frame(width: 26) }
            Text(title).font(.title3.weight(.semibold))
            if let help { HelpButton(help) }
            Spacer()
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
                    Image(systemName: symbol).font(.body).frame(width: 24).foregroundStyle(.primary)
                }
                Text(title).font(.body.weight(.semibold))
                if let help { HelpButton(help) }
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
            HStack(spacing: 8) {
                Text(title).font(.body.weight(.medium))
                if let symbol { Image(systemName: symbol).font(.title3) }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .foregroundStyle(role == .destructive ? Color.red : (isActive ? Color.white : Color.primary))
            .background(Capsule().fill(isActive ? Color.accentColor : Color.primary.opacity(0.09)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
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
            Text(title).font(.body.weight(.medium))
                .frame(maxWidth: .infinity).padding(.vertical, 10)
                .foregroundStyle(role == .destructive ? Color.red : Color.primary)
                .background(Capsule().fill(Color.primary.opacity(0.09)))
        }
        .buttonStyle(.plain)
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
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Banner shown on pages whose features need the helper.
public struct HelperRequiredBanner: View {
    let model: AppModel
    public init(model: AppModel) { self.model = model }
    public var body: some View {
        if !model.isHelperReady {
            CGCard {
                HStack(spacing: 12) {
                    Image(systemName: "lock.shield").font(.title2).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Helper not installed").font(.body.weight(.semibold))
                        Text("Charge control needs a small background helper with administrator rights.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(model.helperOperationInProgress ? "Installing…" : "Install Helper") {
                        Task { await model.installHelper() }
                    }
                    .disabled(model.helperOperationInProgress)
                }
            }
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
                Image(systemName: symbol).foregroundStyle(tint)
                Text(title).font(.callout).foregroundStyle(.secondary)
            }
            Text(value).font(.title2.weight(.semibold)).monospacedDigit()
            if let footnote { Text(footnote).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
