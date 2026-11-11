import SwiftUI
import ChargeGuardShared

/// "What's New in ChargeGuard 1.0" — the feature list of the first release.
struct SettingsWhatsNewSheet: View {
    let onClose: () -> Void

    private struct Feature: Identifiable {
        let symbol: String
        let tint: Color
        let title: String
        let detail: String
        var id: String { title }
    }

    private let features: [Feature] = [
        Feature(symbol: "gauge.with.dots.needle.67percent", tint: .accentColor, title: "Charge limit",
                detail: "Stop charging anywhere from 20% to 100%, enforced by a background helper even when the app is closed."),
        Feature(symbol: "arrow.up.arrow.down", tint: .green, title: "Top Up & Discharge",
                detail: "Charge to 100% once when you need it, or run from the battery down to your limit while plugged in."),
        Feature(symbol: "sailboat.fill", tint: .blue, title: "Sailing & Heat Protection",
                detail: "Avoid tiny top-up cycles near the limit and pause charging when the battery gets warm."),
        Feature(symbol: "slider.horizontal.3", tint: .purple, title: "Calibration",
                detail: "A guided five-step routine that helps keep the battery’s percentage reading accurate."),
        Feature(symbol: "moon.fill", tint: .indigo, title: "Sleep handling",
                detail: "Choose how charging behaves while your Mac sleeps."),
        Feature(symbol: "lightbulb.led.fill", tint: .orange, title: "MagSafe LED",
                detail: "Show the charge limit on the MagSafe light, or turn it off."),
        Feature(symbol: "leaf.fill", tint: .green, title: "Energy tools",
                detail: "Automatic Low Power Mode and a list of apps using significant energy."),
        Feature(symbol: "calendar.badge.clock", tint: .red, title: "Schedules",
                detail: "Change the limit, top up or pause charging automatically at set times."),
        Feature(symbol: "square.2.layers.3d", tint: .teal, title: "Shortcuts, links & CLI",
                detail: "Automate everything with the Shortcuts app, chargeguard:// links or the chargeguard command."),
        Feature(symbol: "chart.xyaxis.line", tint: .pink, title: "History & health",
                detail: "Charts of charge, temperature and power, plus battery health tracking and notifications."),
        Feature(symbol: "menubar.rectangle", tint: .gray, title: "Your menu bar, your way",
                detail: "Pick the icon style and choose exactly what the popover shows."),
    ]

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text("What’s New in ChargeGuard 1.0").font(.title2.weight(.bold))
                Text("The first release — every feature included, free.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 26)
            .padding(.bottom, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(features) { feature in
                        HStack(alignment: .top, spacing: 12) {
                            PBIconTile(symbol: feature.symbol, tint: feature.tint, size: 32)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(feature.title).font(.callout.weight(.semibold))
                                Text(feature.detail)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.horizontal, 28)
                .padding(.bottom, 8)
            }

            Divider()
            HStack {
                Spacer()
                Button("Continue", action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            .padding(16)
        }
        .frame(width: 520, height: 620)
    }
}
