import AppKit
import SwiftUI
import ChargeGuardShared

/// Automations > Shortcuts: the three ways to drive ChargeGuard from outside the app —
/// Shortcuts app actions, the `chargeguard://` URL scheme and the `chargeguard` CLI.
public struct ShortcutsPage: View {
    @Bindable var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        PageScaffold {
            PBPageHeader(title: "Shortcuts",
                         subtitle: "Control charging from the Shortcuts app, links and scripts, or the Terminal.",
                         symbol: SidebarPage.shortcuts.symbol)

            SectionHeader("Shortcuts App", symbol: "square.2.layers.3d",
                          help: "ChargeGuard adds actions to the Shortcuts app. Combine them with automations such as time of day, Focus or connecting a display.")
            ShortcutsAppCard()

            SectionHeader("URL Scheme", symbol: "link",
                          help: "Opening one of these links makes ChargeGuard perform the action. Paste them into a Shortcuts “Open URLs” action, a launcher, a bookmark or use the open command in Terminal.")
            ShortcutsURLCard(model: model)

            SectionHeader("Command Line", symbol: "terminal",
                          help: "The chargeguard tool talks to the same background helper as the app.")
            ShortcutsCLICard(cliInstalled: cliInstalled)
        }
    }

    /// Whether the CLI is present. Previews/snapshots do no file-system I/O and assume it is
    /// installed whenever the helper is.
    private var cliInstalled: Bool {
        model.isPreview ? model.isHelperReady : PBFiles.exists(CGConstants.cliInstallPath)
    }
}

// MARK: - Shortcuts app

private struct ShortcutsAppCard: View {
    private let columns = [GridItem(.adaptive(minimum: 250), spacing: 10)]

    var body: some View {
        CGCard {
            HStack(alignment: .center, spacing: 12) {
                Text("Search for “ChargeGuard” in the Shortcuts app to find these actions.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                PillButton("Open Shortcuts", symbol: "arrow.up.forward.app") {
                    if let url = URL(string: "shortcuts://") { NSWorkspace.shared.open(url) }
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(ShortcutsCatalog.appActions) { item in
                    HStack(spacing: 12) {
                        PBIconTile(symbol: item.symbol, size: 32)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.callout.weight(.semibold))
                            Text(item.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .frame(maxHeight: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.primary.opacity(0.04))
                    )
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

// MARK: - URL scheme

private struct ShortcutsURLCard: View {
    let model: AppModel
    @State private var pendingRun: ShortcutsCatalog.Snippet?

    var body: some View {
        CGCard {
            Text("Opened from outside the app, every link runs immediately — no confirmation — so they work well in automations. “Try” runs one here; long or disruptive actions ask first.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                ForEach(Array(ShortcutsCatalog.urls.enumerated()), id: \.element.id) { index, snippet in
                    if index > 0 { PBDivider() }
                    ShortcutsSnippetRow(snippet: snippet, codeWidth: 250) {
                        Button {
                            if ShortcutsCatalog.needsConfirmation(snippet.text) {
                                pendingRun = snippet
                            } else {
                                run(snippet)
                            }
                        } label: {
                            Label("Try", systemImage: "play.fill")
                        }
                        .buttonStyle(PBSmallButtonStyle(tint: .accentColor))
                        .help("Run \(snippet.text) now")
                    }
                    .padding(.vertical, 7)
                }
            }
            .alert(pendingRun.map { "Run \($0.text)?" } ?? "", isPresented: Binding(
                get: { pendingRun != nil }, set: { if !$0 { pendingRun = nil } })) {
                Button("Run Now") {
                    if let snippet = pendingRun { run(snippet) }
                    pendingRun = nil
                }
                Button("Cancel", role: .cancel) { pendingRun = nil }
            } message: {
                Text(verbatim: pendingRun.flatMap { ShortcutsCatalog.confirmationMessage($0.text) } ?? "")
            }
            PBNote(text: "Pages for open/: \(ShortcutsCatalog.openablePages).", symbol: "rectangle.on.rectangle")
        }
    }
}

extension ShortcutsURLCard {
    /// Runs the link inside this app (no round trip through Launch Services, which could
    /// start another copy of ChargeGuard).
    fileprivate func run(_ snippet: ShortcutsCatalog.Snippet) {
        guard let url = URL(string: snippet.text) else { return }
        URLCommandHandler.handle(url, model: model)
    }
}

// MARK: - Command line

private struct ShortcutsCLICard: View {
    let cliInstalled: Bool
    private let columns = [GridItem(.adaptive(minimum: 380), spacing: 36, alignment: .top)]

    var body: some View {
        CGCard {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Installed together with the helper at")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    PBCodeText(text: CGConstants.cliInstallPath)
                }
                Spacer(minLength: 8)
                if cliInstalled {
                    PBStatusBadge(text: "Installed", color: .green, symbol: "checkmark")
                } else {
                    PBStatusBadge(text: "Not installed", color: .orange, symbol: "xmark")
                }
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 4) {
                ForEach(ShortcutsCatalog.commands) { snippet in
                    ShortcutsSnippetRow(snippet: snippet, codeWidth: nil, stacked: true) { EmptyView() }
                        .padding(.vertical, 5)
                }
            }
            PBNote(text: "Anyone can read the status. Commands that change charging need an administrator account.",
                   symbol: "person.badge.shield.checkmark")
        }
    }
}

// MARK: - Row

/// Code snippet + description + Copy (+ optional extra button). Lays out on one line when
/// there is room, otherwise puts the description under the code.
private struct ShortcutsSnippetRow<Extra: View>: View {
    let snippet: ShortcutsCatalog.Snippet
    let codeWidth: CGFloat?
    var stacked: Bool = false
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        if stacked {
            stackedLayout
        } else {
            ViewThatFits(in: .horizontal) {
                singleLine
                stackedLayout
            }
        }
    }

    private var singleLine: some View {
        HStack(spacing: 14) {
            PBCodeText(text: snippet.text)
                .frame(width: codeWidth, alignment: .leading)
            Text(snippet.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 12)
            PBCopyButton(text: snippet.text)
            extra()
        }
    }

    private var stackedLayout: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                PBCodeText(text: snippet.text)
                Text(snippet.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }
            Spacer(minLength: 8)
            PBCopyButton(text: snippet.text)
            extra()
        }
    }
}
