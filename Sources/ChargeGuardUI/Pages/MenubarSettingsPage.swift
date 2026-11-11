import AppKit
import SwiftUI
import ChargeGuardShared

/// Appearance > Menubar: icon style (with rendered previews), what extra text to show,
/// colour/percentage options, and a live preview on dark and light menu bars.
public struct MenubarSettingsPage: View {
    @Bindable var model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    public init(model: AppModel) { self.model = model }

    private let styleColumns = [GridItem(.adaptive(minimum: 170), spacing: 12)]
    private let sampleColumns = [GridItem(.adaptive(minimum: 180), spacing: 10)]

    public var body: some View {
        PageScaffold {
            PBPageHeader(title: "Menubar",
                         subtitle: "Pick how ChargeGuard looks in your menu bar.",
                         symbol: SidebarPage.menubar.symbol)

            SectionHeader("Live Preview", symbol: "eye")
            livePreview

            SectionHeader("Icon Style", symbol: "paintbrush.pointed")
            CGCard {
                LazyVGrid(columns: styleColumns, spacing: 12) {
                    ForEach(MenuBarIconStyle.allCases) { style in styleTile(style) }
                }
            }

            SectionHeader("Details", symbol: "list.bullet.rectangle")
            CGCard {
                ToggleRow("Status Symbol", symbol: "bolt.fill",
                          subtitle: "A bolt while charging, pause at the limit, minus while discharging.",
                          isOn: $model.prefs.menuBarShowStatusGlyph)
                PBDivider()
                ToggleRow("Power", symbol: "bolt.horizontal",
                          subtitle: "Battery power flow, e.g. +25 W while charging or −5 W on battery.",
                          isOn: $model.prefs.menuBarShowPower)
                PBDivider()
                ToggleRow("Temperature", symbol: "thermometer.medium",
                          subtitle: "Battery temperature in degrees.",
                          isOn: $model.prefs.menuBarShowTemperature)
                PBDivider()
                ToggleRow("Time Remaining", symbol: "clock",
                          subtitle: "Time until empty on battery, or until full while charging.",
                          isOn: $model.prefs.menuBarShowTimeRemaining)
            }

            SectionHeader("Look", symbol: "paintpalette")
            CGCard {
                ToggleRow("Colorful Icon", symbol: "paintpalette",
                          subtitle: "Tint the icon by state (green, orange, blue) instead of matching the menu bar text.",
                          isOn: $model.prefs.menuBarColorful)
                PBDivider()
                SettingRow("Percentage", symbol: "percent",
                           subtitle: model.prefs.showHardwarePercentage
                               ? "Shows the hardware percentage, like the rest of ChargeGuard."
                               : "Shows the macOS percentage, like the rest of ChargeGuard.") {
                    Button("Change in Other…") { model.selectedPage = .other }
                        .buttonStyle(PBSmallButtonStyle())
                        .help("Other › Show Hardware Percentage decides which number ChargeGuard displays everywhere.")
                }
            }
        }
    }

    // MARK: Live preview

    private var livePreview: some View {
        let image = StatusIconRenderer.image(for: MenubarPreviewFactory.model(from: model))
        return CGCard {
            VStack(spacing: 10) {
                MenubarFakeBar(image: image, dark: true)
                MenubarFakeBar(image: image, dark: false)
            }
            Text("In other states")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.top, 4)
            LazyVGrid(columns: sampleColumns, spacing: 10) {
                ForEach(MenubarPreviewFactory.Sample.allCases) { sample in
                    let sampleImage = StatusIconRenderer.image(for: MenubarPreviewFactory.model(from: model, sample: sample))
                    VStack(spacing: 6) {
                        MenubarFakeBar(image: sampleImage, dark: colorScheme == .dark, showsSystemItems: false)
                        Text(sample.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: Style tiles

    private func styleTile(_ style: MenuBarIconStyle) -> some View {
        let selected = model.prefs.menuBarStyle == style
        let image = StatusIconRenderer.image(for: MenubarPreviewFactory.model(from: model, style: style))
        return Button {
            model.prefs.menuBarStyle = style
        } label: {
            VStack(spacing: 10) {
                MenubarFakeBar(image: image, dark: colorScheme == .dark, showsSystemItems: false)
                HStack(spacing: 6) {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(style.title)
                        .font(.callout.weight(selected ? .semibold : .regular))
                        .lineLimit(1)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(selected ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.03))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 2 : 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
