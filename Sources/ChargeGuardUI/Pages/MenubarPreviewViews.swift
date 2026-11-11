import AppKit
import SwiftUI
import ChargeGuardShared

/// Builds throw-away preview models so the real `StatusIconRenderer` can draw the icon for
/// a different style or battery state without touching the live model.
@MainActor
enum MenubarPreviewFactory {
    /// Example states shown in the "other states" gallery.
    enum Sample: CaseIterable, Identifiable {
        case charging, limitReached, discharging, onBattery
        var id: Self { self }

        var title: String {
            switch self {
            case .charging: return "Charging"
            case .limitReached: return "At limit"
            case .discharging: return "Discharging"
            case .onBattery: return "On battery"
            }
        }

        var mode: ControlMode {
            switch self {
            case .charging: return .charging
            case .limitReached: return .limitReached
            case .discharging: return .discharging
            case .onBattery: return .onBattery
            }
        }
    }

    /// A copy of `source` (battery, helper state, prefs) with an optional style override.
    static func model(from source: AppModel, style: MenuBarIconStyle? = nil) -> AppModel {
        let copy = AppModel(preview: true)
        copy.battery = source.battery
        copy.helperStatus = source.helperStatus
        copy.helperConnection = source.helperConnection
        copy.config = source.config
        copy.capabilities = source.capabilities
        var prefs = source.prefs
        if let style { prefs.menuBarStyle = style }
        copy.prefs = prefs
        return copy
    }

    /// A model with the user's icon preferences but an example battery state.
    static func model(from source: AppModel, sample: Sample) -> AppModel {
        let limit = source.config.chargeLimit
        let percent: Int
        switch sample {
        case .charging: percent = max(limit - 18, 20)
        case .limitReached: percent = limit
        case .discharging: percent = min(limit + 11, 100)
        case .onBattery: percent = 45
        }
        let copy = AppModel(preview: true)
        copy.battery = BatterySnapshot.preview(percent: percent, charging: sample == .charging,
                                               plugged: sample != .onBattery)
        var status = HelperStatus.preview(mode: sample.mode, limit: limit)
        status.reading = copy.battery.reading
        status.config = source.config
        copy.helperStatus = status
        copy.helperConnection = .connected
        copy.config = source.config
        copy.capabilities = status.capabilities
        copy.prefs = source.prefs
        return copy
    }
}

/// Draws a status-item image the way the menu bar would: template images take the bar's
/// text colour, coloured images keep their own colours.
struct MenubarIconImage: View {
    let image: NSImage
    let darkBar: Bool

    var body: some View {
        if image.isTemplate {
            Image(nsImage: image)
                .renderingMode(.template)
                .foregroundStyle(darkBar ? Color.white : Color.black.opacity(0.85))
        } else {
            Image(nsImage: image)
        }
    }
}

/// A miniature menu bar over a wallpaper-like gradient, with our icon next to a few
/// generic system items.
struct MenubarFakeBar: View {
    let image: NSImage
    let dark: Bool
    var showsSystemItems: Bool = true

    private var foreground: Color { dark ? .white : .black.opacity(0.85) }

    var body: some View {
        HStack(spacing: 14) {
            if showsSystemItems {
                // Neutral placeholders for the app menus on the left.
                HStack(spacing: 10) {
                    ForEach([40.0, 26, 30, 36], id: \.self) { width in
                        Capsule().fill(foreground.opacity(0.22)).frame(width: width, height: 7)
                    }
                }
            }
            Spacer(minLength: 8)
            // Without the system items the icon is centred, like a close-up of the bar.
            MenubarIconImage(image: image, darkBar: dark)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(foreground.opacity(0.14)))
            if showsSystemItems {
                Image(systemName: "wifi")
                Image(systemName: "magnifyingglass")
                Image(systemName: "switch.2")
                Text(Date.now, format: .dateTime.weekday(.abbreviated).hour().minute())
                    .monospacedDigit()
                    .lineLimit(1)
            } else {
                Spacer(minLength: 8)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(foreground)
        .padding(.horizontal, 14)
        .frame(height: 32)
        .frame(maxWidth: .infinity)
        .background(wallpaper)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 1)
        )
        .environment(\.colorScheme, dark ? .dark : .light)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(dark ? "Preview on a dark menu bar" : "Preview on a light menu bar")
    }

    private var wallpaper: some View {
        ZStack {
            LinearGradient(colors: dark
                           ? [Color(red: 0.10, green: 0.13, blue: 0.28), Color(red: 0.30, green: 0.14, blue: 0.36)]
                           : [Color(red: 0.78, green: 0.86, blue: 0.98), Color(red: 0.97, green: 0.85, blue: 0.89)],
                           startPoint: .leading, endPoint: .trailing)
            (dark ? Color.black.opacity(0.3) : Color.white.opacity(0.45))
        }
    }
}
