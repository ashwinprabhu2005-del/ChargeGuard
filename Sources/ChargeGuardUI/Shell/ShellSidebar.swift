import SwiftUI
import ChargeGuardShared

/// The main window's sidebar: brand header, grouped page list, helper status and the bottom
/// bar with the master power switch, Help and Settings.
struct ShellSidebar: View {
    static let width: CGFloat = 240
    /// Space reserved for the window's traffic-light buttons (transparent title bar).
    static let titleBarInset: CGFloat = 38
    static let rowHeight: CGFloat = 30

    @Bindable var model: AppModel

    private static let sections: [(title: String?, pages: [SidebarPage])] = [
        (nil, [.dashboard]),
        ("Battery Care", [.chargeControl, .sleepBehavior, .energyUse]),
        ("Automations", [.schedule, .shortcuts]),
        ("Appearance", [.popover, .menubar, .other]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: Self.titleBarInset)
            brandHeader
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Self.sections.indices, id: \.self) { i in
                        let section = Self.sections[i]
                        if let title = section.title {
                            Text(title)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .padding(.leading, 12)
                                .padding(.top, 10)
                                .padding(.bottom, 3)
                        }
                        ForEach(section.pages) { page in
                            SidebarRow(page: page, isSelected: model.selectedPage == page) {
                                model.selectedPage = page
                            }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 6)
            }
            // At the minimum window height the list can be a little taller than its space:
            // show the scroller when needed and fade the bottom edge so it reads as scrollable.
            .scrollIndicators(.automatic)
            .mask(
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                        .frame(height: 10)
                }
            )
            Spacer(minLength: 6)
            helperStatus
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            bottomBar
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(ShellSidebarMaterial(reduceTransparency: model.prefs.reduceTransparency))
    }

    // MARK: Header

    private var brandHeader: some View {
        HStack(spacing: 10) {
            ShellAppMark(size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text("ChargeGuard")
                    .font(.system(size: 15, weight: .semibold))
                Text(headerSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .monospacedDigit()
            }
        }
    }

    private var headerSubtitle: String {
        guard model.battery.hasBattery else { return model.mode.title }
        return "\(model.displayPercent)% · \(model.mode.title)"
    }

    // MARK: Helper status

    private var helperStatus: some View {
        let (color, text) = helperSummary
        return Button {
            model.selectedPage = .settings
        } label: {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(text)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Helper details in Settings")
    }

    private var helperSummary: (Color, String) {
        switch model.helperConnection {
        case .connected:
            return (.green, model.helperStatus?.dryRun == true ? "Helper running (test mode)" : "Helper running")
        case .outdated: return (.blue, "Helper update available")
        case .notInstalled: return (.orange, "Helper not installed")
        case .error: return (.red, "Helper not responding")
        case .unknown: return (.secondary, "Checking helper…")
        }
    }

    // MARK: Bottom bar

    /// On, off, or switched on but not enforced because the helper isn't running.
    private var powerState: SidebarPowerButton.State {
        guard model.config.controlEnabled else { return .off }
        return model.isHelperReady ? .on : .waiting
    }

    private var powerSubtitle: String {
        switch powerState {
        case .on: return "On"
        case .off: return "Off"
        case .waiting: return model.helperConnection == .unknown ? "Waiting for helper" : "Not active"
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            SidebarPowerButton(state: powerState) {
                model.setControlEnabled(!model.config.controlEnabled)
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Charge Control")
                    .font(.system(size: 11.5, weight: .semibold))
                Text(powerSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(powerState.color)
            }
            .lineLimit(1)
            .fixedSize()
            .accessibilityHidden(true)
            Spacer(minLength: 4)
            SidebarCircleButton(symbol: "questionmark", help: "Help", isSelected: model.selectedPage == .help) {
                model.selectedPage = .help
            }
            SidebarCircleButton(symbol: "gearshape", help: "Settings", isSelected: model.selectedPage == .settings) {
                model.selectedPage = .settings
            }
        }
    }
}

// MARK: - Pieces

/// One selectable page row.
private struct SidebarRow: View {
    let page: SidebarPage
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: page.symbol)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 22)
                Text(page.title)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: ShellSidebar.rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(hovering ? 0.05 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Master enable switch, drawn as a round power button: green while charge control is on
/// and enforced, orange while it is switched on but the helper isn't running.
private struct SidebarPowerButton: View {
    enum State {
        case on, off, waiting
        var color: Color {
            switch self {
            case .on: return .green
            case .off: return .secondary
            case .waiting: return .orange
            }
        }
    }

    let state: State
    let action: () -> Void
    @SwiftUI.State private var hovering = false

    private var filled: Bool { state != .off }

    var body: some View {
        Button(action: action) {
            Image(systemName: "power")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(filled ? Color.white : Color.secondary)
                .frame(width: 36, height: 36)
                .background(
                    Circle().fill(filled ? AnyShapeStyle(state.color.gradient)
                                         : AnyShapeStyle(Color.primary.opacity(hovering ? 0.14 : 0.08)))
                )
                .overlay(Circle().strokeBorder(Color.primary.opacity(filled ? 0 : 0.08)))
                .shadow(color: filled ? state.color.opacity(0.35) : .clear, radius: 6, y: 1)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel("Charge control")
        .accessibilityValue(state == .on ? "On" : state == .off ? "Off" : "On, not active until the helper runs")
    }

    private var help: String {
        switch state {
        case .on: return "Charge control is on — click to let macOS charge normally"
        case .off: return "Charge control is off — click to enforce your charge limit"
        case .waiting: return "Charge control is switched on but not active: install or start the helper (Settings › Helper). Click to switch it off."
        }
    }
}

private struct SidebarCircleButton: View {
    let symbol: String
    let help: String
    let isSelected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.8))
                .frame(width: 32, height: 32)
                .background(
                    Circle().fill(isSelected ? Color.accentColor.opacity(0.2) : Color.primary.opacity(hovering ? 0.14 : 0.08))
                )
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// ChargeGuard's mark: a shield with a bolt on a green gradient tile.
struct ShellAppMark: View {
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.30, green: 0.82, blue: 0.45), Color(red: 0.10, green: 0.58, blue: 0.42)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing))
            .overlay(
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: size * 0.52, weight: .semibold))
                    .foregroundStyle(.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .frame(width: size, height: size)
            .shadow(color: Color.black.opacity(0.18), radius: 2, y: 1)
            .accessibilityHidden(true)
    }
}
