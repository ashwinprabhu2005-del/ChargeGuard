import SwiftUI
import ChargeGuardShared

/// How a `HelperConnection` is presented (label, colour, symbol, explanation).
struct SettingsHelperState {
    let title: String
    let detail: String
    let color: Color
    let symbol: String
    let installTitle: String
    /// Whether the install button should be the prominent call to action.
    let installIsPrimary: Bool

    init(_ connection: HelperConnection) {
        switch connection {
        case .unknown:
            title = "Checking…"
            detail = "Looking for the background helper."
            color = .secondary
            symbol = "ellipsis"
            installTitle = "Install Helper"
            installIsPrimary = false
        case .notInstalled:
            title = "Not installed"
            detail = "Charge limits, discharge and schedules need the helper. Installing asks for an administrator password once."
            color = .orange
            symbol = "xmark"
            installTitle = "Install Helper"
            installIsPrimary = true
        case .connected:
            title = "Connected"
            detail = "The helper is running and managing charging, even when this app is closed."
            color = .green
            symbol = "checkmark"
            installTitle = "Reinstall Helper"
            installIsPrimary = false
        case .outdated(let installed):
            title = "Update available"
            detail = "The running helper is version \(installed); this app includes \(CGConstants.helperVersion). Update to keep them in sync."
            color = .orange
            symbol = "arrow.triangle.2.circlepath"
            installTitle = "Update Helper"
            installIsPrimary = true
        case .error(let message):
            title = "Not responding"
            detail = message.isEmpty ? "The helper did not answer." : message
            color = .red
            symbol = "exclamationmark"
            installTitle = "Reinstall Helper"
            installIsPrimary = true
        }
    }
}

/// Settings > Helper: connection state, versions, detected hardware, dry-run flag, errors
/// and the Install / Reinstall / Update button.
struct SettingsHelperCard: View {
    @Bindable var model: AppModel

    private var state: SettingsHelperState { SettingsHelperState(model.helperConnection) }
    private let columns = [GridItem(.adaptive(minimum: 240), spacing: 44, alignment: .top)]

    var body: some View {
        CGCard {
            HStack(alignment: .top, spacing: 14) {
                PBIconTile(symbol: "lock.shield.fill", tint: state.color == .secondary ? .accentColor : state.color, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Background Helper").font(.body.weight(.semibold))
                    Text(state.detail)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                PBStatusBadge(text: state.title, color: state.color, symbol: state.symbol)
            }

            PBDivider()

            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                PBInfoRow("App version", CGConstants.appVersion)
                PBInfoRow("Helper version", helperVersionText)
                PBInfoRow("Charging keys", chargingKeysText)
                PBInfoRow("Adapter keys", adapterKeysText)
                PBInfoRow("MagSafe LED", model.capabilities.hasMagSafeLED ? "Available (ACLC)" : "Not available")
                PBInfoRow("Model", model.capabilities.modelIdentifier.isEmpty ? "Unknown" : model.capabilities.modelIdentifier)
                PBInfoRow("Dry run", dryRunText)
                PBInfoRow("Running since", runningSinceText)
            }

            if model.helperStatus?.dryRun == true {
                PBNote(text: "Dry-run mode: the helper decides and logs what it would do, but never writes to the hardware.",
                       symbol: "testtube.2", tint: .purple)
            }
            if !model.capabilities.supportsChargeLimit && model.isHelperReady {
                PBNote(text: model.chargeLimitingUnavailableReason,
                       symbol: "exclamationmark.triangle.fill", tint: .orange)
            }
            if let limit = model.systemChargeLimitBelowFull {
                PBNote(text: "The macOS Charge Limit is \(limit)%. macOS stops charging there whatever ChargeGuard decides, so Top Up and calibration can’t charge to full. Set System Settings › Battery › Charge Limit to 100%.",
                       symbol: "exclamationmark.triangle.fill", tint: .orange)
            }
            if let helperError = model.helperStatus?.lastError, !helperError.isEmpty {
                errorRow(title: "Helper reported", message: helperError, dismiss: nil)
            }
            if let appError = model.lastError, !appError.isEmpty {
                errorRow(title: "Last error", message: appError) { model.lastError = nil }
            }

            PBDivider()

            HStack(spacing: 12) {
                if model.helperOperationInProgress {
                    ProgressView().controlSize(.small)
                    Text("Waiting for the helper… approve the password prompt if one appears.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    Text("The helper is installed into \(helperFolder) and runs as a system service.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                PillButton(model.helperOperationInProgress ? "Working…" : state.installTitle,
                           symbol: "arrow.down.circle", isActive: state.installIsPrimary) {
                    Task { await model.installHelper() }
                }
                .disabled(model.helperOperationInProgress)
            }
        }
    }

    // MARK: Pieces

    private func errorRow(title: String, message: String, dismiss: (() -> Void)?) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if let dismiss {
                Button("Dismiss", action: dismiss).buttonStyle(PBSmallButtonStyle())
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.08)))
    }

    // MARK: Values

    private var helperFolder: String { (CGConstants.helperInstallPath as NSString).deletingLastPathComponent }

    private var helperVersionText: String {
        if case .outdated(let installed) = model.helperConnection { return "\(installed) (bundled \(CGConstants.helperVersion))" }
        guard let version = model.helperStatus?.helperVersion else { return "—" }
        return version == CGConstants.helperVersion ? version : "\(version) (bundled \(CGConstants.helperVersion))"
    }

    private var chargingKeysText: String {
        switch model.capabilities.chargingScheme {
        case .chte: return "CHTE"
        case .ch0bch0c: return "CH0B + CH0C"
        case .adapterOnly: return "None (adapter mode)"
        case .none: return "Not found"
        }
    }

    private var adapterKeysText: String {
        switch model.capabilities.adapterScheme {
        case .chie: return "CHIE"
        case .ch0i: return "CH0I"
        case .none: return "Not found"
        }
    }

    private var dryRunText: String {
        guard let status = model.helperStatus else { return "—" }
        return status.dryRun ? "On" : "Off"
    }

    private var runningSinceText: String {
        guard let started = model.helperStatus?.startedAt else { return "—" }
        return started.formatted(date: .abbreviated, time: .shortened)
    }
}
