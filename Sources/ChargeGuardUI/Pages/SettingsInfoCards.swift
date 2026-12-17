import SwiftUI
import ChargeGuardShared

/// Warning shown when another charge manager's helper (AlDente) is installed. ChargeGuard
/// only detects it — it never changes or removes another app.
struct SettingsConflictCard: View {
    @Bindable var model: AppModel

    private let steps = [
        "Quit AlDente from its menu bar icon.",
        "In AlDente’s settings, turn off or uninstall its helper — or remove the app if you no longer use it.",
        "Click Re-apply Now so ChargeGuard writes its charging settings again.",
    ]

    private var title: String {
        model.conflictingToolRunning ? "Another battery tool is running" : "Another battery tool is installed"
    }

    private var detail: String {
        model.conflictingToolRunning
            ? "AlDente is running on this Mac. Two charge managers change the same hardware settings and undo each other, so your limit may not hold."
            : "AlDente’s helper is installed but not running right now. Keep AlDente quit while you use ChargeGuard — if it starts again, the two will undo each other’s settings."
    }

    var body: some View {
        CGCard {
            HStack(alignment: .top, spacing: 14) {
                PBIconTile(symbol: "exclamationmark.triangle.fill", tint: model.conflictingToolRunning ? .orange : .yellow, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.semibold))
                    Text(detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                PillButton(model.reapplyConfirmedAt == nil ? "Re-apply Now" : "Re-applied",
                           symbol: model.reapplyConfirmedAt == nil ? "arrow.clockwise" : "checkmark") { model.perform(.reapply) }
                    .disabled(!model.isHelperReady)
                    .help("Write ChargeGuard’s charging settings to the hardware again (no password needed).")
            }
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(index + 1)")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(Circle().fill(Color.orange))
                        Text(step)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.leading, 54)
            PBNote(text: "ChargeGuard never modifies or removes other apps; it only warns you.", symbol: "hand.raised")
                .padding(.leading, 54)
        }
        .overlay(
            RoundedRectangle(cornerRadius: CGTheme.cornerRadius, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.45), lineWidth: 1)
        )
    }
}

/// "Everything is free" card.
struct SettingsLicenseCard: View {
    var body: some View {
        CGCard {
            HStack(alignment: .top, spacing: 14) {
                PBIconTile(symbol: "gift.fill", tint: .pink, size: 40)
                VStack(alignment: .leading, spacing: 6) {
                    Text("All features are free. No account, no tracking.")
                        .font(.body.weight(.semibold))
                    Text("No subscriptions, no in-app purchases and nothing locked — every feature is included for everyone.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Version, What's New and Launch at Login.
struct SettingsAboutCard: View {
    @Bindable var model: AppModel
    @State private var showWhatsNew = false

    var body: some View {
        CGCard {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: "bolt.shield.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: [Color.green, Color.teal],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing))
                    )
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(CGConstants.appName).font(.title3.weight(.semibold))
                    Text("Version \(CGConstants.appVersion) · Helper \(CGConstants.helperVersion)")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 12)
                PillButton("What’s New", symbol: "sparkles") { showWhatsNew = true }
            }
            PBDivider()
            ToggleRow("Launch at Login", symbol: "arrow.right.circle",
                      subtitle: "Start ChargeGuard in the menu bar when you log in. The helper keeps managing charging either way.",
                      isOn: $model.prefs.launchAtLogin)
            if model.prefs.launchAtLogin && !model.isPreview && LaunchAtLogin.requiresApproval {
                PBNote(text: "macOS is waiting for your approval: allow ChargeGuard in System Settings › General › Login Items.",
                       symbol: "exclamationmark.triangle.fill", tint: .orange)
            }
        }
        .sheet(isPresented: $showWhatsNew) {
            SettingsWhatsNewSheet { showWhatsNew = false }
        }
    }
}
