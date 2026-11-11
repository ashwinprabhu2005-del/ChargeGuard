import SwiftUI
import ChargeGuardShared

/// Helper-state, conflict and error notices shown at the top of the popover (and reused by
/// onboarding). Renders nothing when everything is fine.
struct ShellBanners: View {
    let model: AppModel
    var showConflict = true
    var showErrors = true

    var body: some View {
        VStack(spacing: 8) {
            helperBanner
            if showConflict && model.conflictingToolDetected {
                ShellBanner(symbol: "exclamationmark.triangle.fill", tint: .yellow,
                            title: "Another charge manager is installed",
                            message: "AlDente's helper was found. Two tools controlling charging will fight — quit AlDente and disable its helper.")
            }
            if showErrors, let error = model.lastError {
                ShellBanner(symbol: "xmark.octagon.fill", tint: .red, title: "Something went wrong", message: error,
                            onDismiss: { model.lastError = nil })
            }
        }
    }

    @ViewBuilder
    private var helperBanner: some View {
        switch model.helperConnection {
        case .notInstalled:
            ShellBanner(symbol: "lock.shield.fill", tint: .orange, title: "Helper not installed",
                        message: "Charge limits need a small background helper. You'll be asked for your password once.",
                        actionTitle: model.helperOperationInProgress ? "Installing…" : "Install",
                        actionDisabled: model.helperOperationInProgress,
                        action: { Task { await model.installHelper() } })
        case .outdated(let installed):
            ShellBanner(symbol: "arrow.triangle.2.circlepath", tint: .blue, title: "Helper update available",
                        message: "Installed version \(installed); this app includes \(CGConstants.helperVersion).",
                        actionTitle: model.helperOperationInProgress ? "Updating…" : "Update",
                        actionDisabled: model.helperOperationInProgress,
                        action: { Task { await model.installHelper() } })
        case .error(let message):
            ShellBanner(symbol: "bolt.horizontal.circle", tint: .orange, title: "Helper not responding", message: message,
                        actionTitle: "Retry", action: { Task { await model.refresh() } })
        case .connected, .unknown:
            EmptyView()
        }
    }
}
