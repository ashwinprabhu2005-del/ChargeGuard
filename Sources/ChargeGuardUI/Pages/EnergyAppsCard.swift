import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ChargeGuardShared
import BatteryKit

/// "Apps Using Significant Energy": threshold picker, refresh, and one row per app with
/// its icon, energy impact bar and a Quit button (regular apps only, after confirmation).
struct EnergyAppsCard: View {
    @Bindable var model: AppModel
    @State private var refreshing = false
    @State private var refreshAgain = false
    @State private var lastUpdated: Date?
    @State private var appToQuit: EnergyApp?

    private var loading: Bool { refreshing || model.energyAppsLoading }

    private var apps: [EnergyApp] {
        model.energyApps
            .filter { $0.energyImpact >= model.prefs.energyThreshold.value }
            .sorted { $0.energyImpact > $1.energyImpact }
    }

    var body: some View {
        CGCard {
            header
            CGRowDivider()
            if apps.isEmpty {
                emptyState
            } else {
                list
            }
        }
        // Runs on appear and again whenever the threshold changes.
        .task(id: model.prefs.energyThreshold) { await refresh() }
        .alert(appToQuit.map { "Quit \($0.name)?" } ?? "Quit app?",
               isPresented: Binding(get: { appToQuit != nil }, set: { if !$0 { appToQuit = nil } }),
               presenting: appToQuit) { app in
            Button("Quit") { quit(app) }
            Button("Cancel", role: .cancel) {}
        } message: { app in
            Text("\(app.name) will be asked to quit, just as if you chose Quit from its menu. It may ask you to save open documents first.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Text("Show above:").font(.callout).foregroundStyle(.secondary)
            Picker("Show above", selection: $model.prefs.energyThreshold) {
                ForEach(EnergyThreshold.allCases) { t in Text(t.title).tag(t) }
            }
            .labelsHidden()
            .fixedSize()
            Spacer(minLength: 8)
            if let lastUpdated, !loading {
                Text("Updated \(lastUpdated.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Button {
                Task { await refresh() }
            } label: {
                if loading {
                    ProgressView().controlSize(.small).frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.clockwise").frame(width: 16, height: 16)
                }
            }
            .buttonStyle(.bordered)
            .disabled(loading)
            .help("Measure energy use again (takes a couple of seconds)")
            .accessibilityLabel("Refresh")
        }
    }

    // MARK: List

    private var list: some View {
        let maxImpact = max(apps.first?.energyImpact ?? 1, 1)
        return VStack(spacing: 0) {
            HStack {
                Text("App")
                Spacer()
                Text("Energy impact")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.trailing, 70)
            .padding(.bottom, 6)

            ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                if index > 0 { CGRowDivider(inset: 44) }
                EnergyAppRow(app: app, fraction: app.energyImpact / maxImpact,
                             canQuit: canQuit(app)) {
                    appToQuit = app
                }
            }
        }
        .opacity(loading ? 0.6 : 1)
        .animation(.smooth(duration: 0.2), value: apps.map(\.id))
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: loading ? "hourglass" : "leaf.circle")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(loading ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.green))
            Text(loading ? "Measuring energy use…" : "No apps are using significant energy")
                .font(.headline)
            if !loading {
                Text("Nothing is above \(model.prefs.energyThreshold.title.lowercased()) right now. Lower the threshold to see more.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
    }

    // MARK: Actions

    /// Measures again. A request arriving mid-measurement (e.g. the threshold changed)
    /// is coalesced into one more pass afterwards instead of being dropped.
    private func refresh() async {
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        repeat {
            refreshAgain = false
            await model.refreshEnergyApps()
        } while refreshAgain
        refreshing = false
        lastUpdated = Date()
    }

    /// Only regular (Dock) apps can be asked to quit; background agents and daemons
    /// are left alone. Preview data uses made-up process IDs, so there any app with a
    /// bundle counts as quittable purely for display.
    private func canQuit(_ app: EnergyApp) -> Bool {
        if model.isPreview { return app.bundlePath != nil }
        guard app.pid != ProcessInfo.processInfo.processIdentifier,
              let running = NSRunningApplication(processIdentifier: app.pid) else { return false }
        return running.activationPolicy == .regular
    }

    private func quit(_ app: EnergyApp) {
        guard !model.isPreview, canQuit(app),
              let running = NSRunningApplication(processIdentifier: app.pid) else { return }
        // terminate() sends a normal Quit request (like ⌘Q); the app may still ask to save.
        running.terminate()
        Task {
            try? await Task.sleep(for: .seconds(2))
            await refresh()
        }
    }
}

/// One app: icon, name, impact bar + value, Quit button.
struct EnergyAppRow: View {
    let app: EnergyApp
    /// Impact relative to the heaviest app in the list (0…1), for the bar length.
    let fraction: Double
    let canQuit: Bool
    let onQuit: () -> Void

    /// Same scale as Activity Monitor's Energy Impact column.
    private var tint: Color {
        switch app.energyImpact {
        case 30...: return .red
        case 10...: return .orange
        default: return .green
        }
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(nsImage: EnergyAppIconCache.icon(for: app.bundlePath))
                .resizable()
                .interpolation(.high)
                .frame(width: 32, height: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(app.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.07))
                        Capsule().fill(tint)
                            .frame(width: max(geo.size.width * min(max(fraction, 0), 1), 6))
                    }
                }
                .frame(height: 6)
            }
            Text(String(format: "%.1f", app.energyImpact))
                .font(.callout.weight(.semibold))
                .monospacedDigit()
                .frame(width: 52, alignment: .trailing)
            Button("Quit", action: onQuit)
                .controlSize(.small)
                .disabled(!canQuit)
                .frame(width: 58, alignment: .trailing)
                .help(canQuit ? "Ask \(app.name) to quit" : "Background process — it can't be quit from here")
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(app.name), energy impact \(String(format: "%.1f", app.energyImpact))")
    }
}

/// App icons are looked up once per bundle path; NSWorkspace icon lookups hit the disk.
@MainActor
enum EnergyAppIconCache {
    private static var cache: [String: NSImage] = [:]
    private static let generic = NSWorkspace.shared.icon(for: .applicationBundle)

    static func icon(for bundlePath: String?) -> NSImage {
        guard let path = bundlePath, FileManager.default.fileExists(atPath: path) else { return generic }
        if let cached = cache[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        cache[path] = image
        return image
    }
}
