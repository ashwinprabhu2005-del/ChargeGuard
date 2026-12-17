import SwiftUI
import ChargeGuardShared

/// Helper-state, conflict and error notices shown at the top of the popover (and reused by
/// onboarding and the main window). Renders nothing when everything is fine.
struct ShellBanners: View {
    let model: AppModel
    var showConflict = true
    var showErrors = true
    var showHelper = true

    var body: some View {
        VStack(spacing: 8) {
            if showHelper { helperBanner }
            if showConflict { ShellConflictNotice(model: model) }
            if showHelper, let limit = model.systemChargeLimitBelowFull {
                ShellCompactNote(symbol: "exclamationmark.triangle", tint: .orange,
                                 text: "macOS Charge Limit is \(limit)% — set it to 100% in System Settings › Battery.")
                    .help("macOS stops charging at its own limit whatever ChargeGuard decides, so Top Up and calibration can’t charge to full.")
            }
            if showErrors { ShellErrorBanner(model: model) }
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

/// `model.lastError`: blue "Not now" for an expected refusal from the helper (e.g. "already
/// at the limit"), red "Something went wrong" for failures.
struct ShellErrorBanner: View {
    let model: AppModel

    var body: some View {
        if let error = model.lastError {
            if model.lastErrorIsRefusal {
                ShellBanner(symbol: "info.circle.fill", tint: .blue, title: "Not now", message: error,
                            onDismiss: { model.lastError = nil })
            } else {
                ShellBanner(symbol: "xmark.octagon.fill", tint: .red, title: "Something went wrong", message: error,
                            onDismiss: { model.lastError = nil })
            }
        }
    }
}

/// Another charge manager: a strong warning while it is running, a one-line dismissible
/// reminder while it is only installed.
struct ShellConflictNotice: View {
    let model: AppModel

    var body: some View {
        if model.conflictingToolRunning {
            ShellBanner(symbol: "exclamationmark.triangle.fill", tint: .yellow,
                        title: "AlDente is running",
                        message: "Two charge managers change the same battery settings and undo each other. Quit AlDente while you use ChargeGuard.")
        } else if model.conflictingToolDetected && !model.conflictNoteDismissed {
            ShellCompactNote(symbol: "exclamationmark.triangle", tint: .orange,
                             text: "AlDente is installed but not running — keep it quit.",
                             actionTitle: model.isHelperReady ? (model.reapplyConfirmedAt == nil ? "Re-apply" : "Re-applied ✓") : nil,
                             actionHelp: "Write ChargeGuard's charging settings to the hardware again",
                             action: { model.perform(.reapply) },
                             onDismiss: { model.dismissConflictNote() })
        }
    }
}
