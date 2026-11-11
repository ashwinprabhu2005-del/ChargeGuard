import SwiftUI
import AppKit
import ChargeGuardShared

/// First-launch walkthrough, presented as a sheet on the main window:
/// welcome → how it works → install helper → recommended settings → done.
/// It can be reopened from Settings (sets `model.showOnboarding`).
public struct OnboardingView: View {
    @Bindable var model: AppModel
    @State private var step: Step
    /// "Start at login" choice on the Recommended step (on by default; applied when the
    /// user moves on from that step, so skipping onboarding changes nothing).
    @State private var startAtLogin = true
    @State private var sawRecommended = false

    public init(model: AppModel) {
        self.model = model
        self._step = State(initialValue: .welcome)
    }

    /// For previews/snapshots of a specific step.
    init(model: AppModel, step: Step) {
        self.model = model
        self._step = State(initialValue: step)
    }

    /// Snapshot entry point: the onboarding sheet at step `index` (0 = welcome … 4 = done).
    public static func snapshot(model: AppModel, stepIndex: Int) -> some View {
        OnboardingView(model: model, step: Step(rawValue: stepIndex) ?? .welcome)
    }

    enum Step: Int, CaseIterable {
        case welcome, howItWorks, helper, recommended, done
    }

    public var body: some View {
        VStack(spacing: 0) {
            Group {
                switch step {
                case .welcome: welcome
                case .howItWorks: howItWorks
                case .helper: helperStep
                case .recommended: recommended
                case .done: done
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 40)
            .padding(.top, 34)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))
            .id(step)

            footer
        }
        .frame(width: 620, height: 560)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: Steps

    private var welcome: some View {
        VStack(spacing: 18) {
            ShellAppMark(size: 76)
                .padding(.top, 10)
            VStack(spacing: 8) {
                Text("Welcome to ChargeGuard")
                    .font(.system(size: 28, weight: .bold))
                Text("Keep your battery healthy by charging only as far as you need — and still get a full charge whenever you want one.")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 460)
            }
            HStack(spacing: 8) {
                featureChip("Charge limit", symbol: "battery.75percent")
                featureChip("Top Up & Discharge", symbol: "plusminus.circle")
                featureChip("Heat protection", symbol: "thermometer.sun")
                featureChip("Schedules", symbol: "calendar.badge.clock")
            }
            .padding(.top, 4)
            Text("Free and open — every feature, no account, no subscription.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            if model.conflictingToolDetected {
                conflictWarning
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 22) {
            stepTitle("How it works", subtitle: "Three things worth knowing before you start.")
            explainer(symbol: "battery.75percent", tint: .green, title: "Charging stops at your limit",
                      text: "Lithium-ion batteries wear faster when they sit at 100%. ChargeGuard pauses charging at your limit — 80% is a good everyday choice — while your Mac keeps running on adapter power.")
            explainer(symbol: "lock.shield.fill", tint: .orange, title: "A small helper does the work",
                      text: "Changing how the battery charges needs administrator rights. A tiny background helper takes care of it and only accepts a handful of safe commands from the app.")
            explainer(symbol: "arrow.uturn.backward.circle.fill", tint: .blue, title: "Always reversible",
                      text: "Turn charge control off or remove the helper at any time and your Mac charges exactly like before. Quitting the app leaves the helper running, so your limit keeps working.")
        }
    }

    private var helperStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            stepTitle("Install the helper", subtitle: "macOS asks for your password once. The helper starts automatically from then on.")
            CGCard {
                HStack(spacing: 14) {
                    ZStack {
                        Circle().fill(helperTint.opacity(0.16)).frame(width: 52, height: 52)
                        Image(systemName: helperSymbol)
                            .font(.system(size: 22, weight: .semibold))
                            .foregroundStyle(helperTint)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(helperTitle).font(.system(size: 15, weight: .semibold))
                        Text(helperDetail)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    if !model.isHelperReady || isOutdated {
                        Button {
                            Task { await model.installHelper() }
                        } label: {
                            if model.helperOperationInProgress {
                                HStack(spacing: 6) {
                                    ProgressView().controlSize(.small)
                                    Text("Installing…")
                                }
                            } else {
                                Text(isOutdated ? "Update Helper" : "Install Helper")
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(model.helperOperationInProgress)
                    }
                }
            }
            if let error = model.lastError {
                ShellBanner(symbol: "xmark.octagon.fill", tint: .red, title: "The helper isn't installed yet", message: error,
                            onDismiss: { model.lastError = nil })
            }
            if model.conflictingToolDetected { conflictWarning }
            Text("You can skip this step and install the helper later from Settings. Until then ChargeGuard shows battery details but can't limit charging.")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var recommended: some View {
        VStack(alignment: .leading, spacing: 12) {
            stepTitle("Recommended settings", subtitle: "Good defaults for a Mac that's plugged in most of the day. You can change everything later.")
            CGCard {
                HStack {
                    Text("Charge limit").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Text("\(model.config.chargeLimit)%")
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }
                HStack(spacing: 6) {
                    ForEach([60, 70, 80, 90, 100], id: \.self) { value in
                        PopoverPresetChip(value: value, isSelected: model.config.chargeLimit == value, isEnabled: true) {
                            model.setChargeLimit(value)
                        }
                    }
                }
                Text("80% balances battery longevity and everyday runtime.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            CGCard {
                Toggle(isOn: $startAtLogin) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start ChargeGuard at login (recommended)").font(.system(size: 13, weight: .semibold))
                        Text("Keeps the menu bar icon and notifications after a restart. The helper enforces your limit either way.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                .onAppear { sawRecommended = true }
            }
            CGCard {
                HStack {
                    Text("When the Mac sleeps").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Picker("When the Mac sleeps", selection: Binding(
                        get: { model.config.sleepBehavior },
                        set: { value in model.updateConfig { $0.sleepBehavior = value } })) {
                        ForEach(SleepBehavior.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                Text(model.config.sleepBehavior.explanation)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                Text("Turn off macOS's Optimized Battery Charging. It works on its own schedule and can hold the battery at a different level than your limit. On macOS 26.4 and later, also leave the macOS Charge Limit at 100%.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Battery Settings…") { Self.openBatterySettings() }
                    .controlSize(.small)
                    .fixedSize()
            }
        }
    }

    private var done: some View {
        VStack(spacing: 18) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 64))
                .foregroundStyle(.green)
                .padding(.top, 20)
            Text("You're all set")
                .font(.system(size: 28, weight: .bold))
            VStack(alignment: .leading, spacing: 10) {
                summaryRow(symbol: "battery.75percent", text: model.config.chargeLimit >= 100
                           ? "No charge limit — the battery charges to 100%"
                           : "Charging stops at \(model.config.chargeLimit)%")
                summaryRow(symbol: model.isHelperReady ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                           text: model.isHelperReady ? "Helper installed and running"
                                                     : "Helper not installed — install it from Settings to enforce the limit")
                summaryRow(symbol: "menubar.arrow.up.rectangle",
                           text: "Click the battery icon in the menu bar for quick controls; right-click for actions.")
            }
            .frame(maxWidth: 440, alignment: .leading)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if step != .done {
                Button("Skip") { finish() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if step != .welcome {
                Button("Back") { go(-1) }
                    .controlSize(.large)
            }
            Button(step == .done ? "Get Started" : "Continue") {
                step == .done ? finish() : go(1)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        // Page dots stay centred regardless of which buttons are on either side.
        .overlay {
            HStack(spacing: 7) {
                ForEach(Step.allCases, id: \.self) { s in
                    Capsule()
                        .fill(s == step ? Color.accentColor : Color.primary.opacity(0.18))
                        .frame(width: s == step ? 18 : 7, height: 7)
                }
            }
            .animation(.snappy, value: step)
            .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
        }
        .background(Color.primary.opacity(0.03))
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
    }

    // MARK: Building blocks

    private func stepTitle(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 24, weight: .bold))
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func explainer(symbol: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.15)))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func featureChip(_ title: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.accentColor)
            Text(title).font(.system(size: 11.5, weight: .medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
    }

    private func summaryRow(symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)
            Text(text)
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var conflictWarning: some View {
        if model.conflictingToolRunning {
            ShellBanner(symbol: "exclamationmark.triangle.fill", tint: .yellow,
                        title: "AlDente is running",
                        message: "Two charge managers will fight over the same battery settings. Quit AlDente and disable its helper (in AlDente's settings) before using ChargeGuard.")
        } else {
            ShellCompactNote(symbol: "exclamationmark.triangle", tint: .orange,
                             text: "AlDente is installed but not running — keep it quit while you use ChargeGuard.")
        }
    }

    // MARK: Helper state

    private var isOutdated: Bool {
        if case .outdated = model.helperConnection { return true }
        return false
    }

    private var helperTint: Color {
        switch model.helperConnection {
        case .connected: return .green
        case .outdated: return .blue
        case .error: return .red
        default: return .orange
        }
    }

    private var helperSymbol: String {
        switch model.helperConnection {
        case .connected: return "checkmark.shield.fill"
        case .outdated: return "arrow.triangle.2.circlepath"
        case .error: return "exclamationmark.shield.fill"
        default: return "lock.shield.fill"
        }
    }

    private var helperTitle: String {
        switch model.helperConnection {
        case .connected: return "Helper installed"
        case .outdated(let v): return "Helper \(v) needs an update"
        case .error: return "Helper not responding"
        case .notInstalled: return "Helper not installed"
        case .unknown: return "Checking…"
        }
    }

    private var helperDetail: String {
        switch model.helperConnection {
        case .connected: return "Running version \(model.helperStatus?.helperVersion ?? CGConstants.helperVersion). You're ready to go."
        case .outdated: return "This app includes version \(CGConstants.helperVersion)."
        case .error(let message): return message
        case .notInstalled, .unknown: return "Installs to /Library/PrivilegedHelperTools and starts automatically."
        }
    }

    // MARK: Navigation

    private func go(_ delta: Int) {
        guard let next = Step(rawValue: step.rawValue + delta) else { return }
        if step == .recommended && delta > 0 { applyStartAtLogin() }
        withAnimation(.snappy(duration: 0.25)) { step = next }
    }

    private func applyStartAtLogin() {
        guard sawRecommended, model.prefs.launchAtLogin != startAtLogin else { return }
        model.prefs.launchAtLogin = startAtLogin
    }

    private func finish() {
        if step == .recommended { applyStartAtLogin() }
        model.prefs.onboardingCompleted = true
        model.showOnboarding = false
        // Ask for notification permission now that the user knows what ChargeGuard does
        // (not on top of the welcome screen at first launch).
        if !model.isPreview && model.prefs.anyNotificationEnabled {
            NotificationManager.shared.requestAuthorizationIfNeeded { [weak model] in
                model?.refreshNotificationAuthorization()
            }
        }
    }

    static func openBatterySettings() {
        let candidates = ["x-apple.systempreferences:com.apple.Battery-Settings.extension",
                          "x-apple.systempreferences:com.apple.preference.battery"]
        for string in candidates {
            if let url = URL(string: string), NSWorkspace.shared.open(url) { return }
        }
    }
}
