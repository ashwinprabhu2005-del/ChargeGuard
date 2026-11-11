import AppKit
import SwiftUI
import ChargeGuardShared

/// Disclosure style for FAQ entries: full-width clickable question with a rotating
/// chevron on the right, answer underneath.
struct HelpDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy(duration: 0.22)) { configuration.isExpanded.toggle() }
            } label: {
                HStack(spacing: 10) {
                    configuration.label
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(configuration.isExpanded ? "Collapse" : "Expand")

            if configuration.isExpanded {
                configuration.content
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
    }
}

/// Rounded search field used at the top of the Help page.
struct HelpSearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search help", text: $text)
                .textFieldStyle(.plain)
                .font(.body)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

/// One FAQ category card with its (filtered) questions.
struct HelpCategoryCard: View {
    let category: HelpContent.Category
    let items: [HelpContent.FAQ]
    @Binding var expanded: Set<String>

    var body: some View {
        CGCard(padding: 14) {
            HStack(spacing: 8) {
                Image(systemName: category.symbol)
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22)
                Text(category.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { PBDivider() }
                    DisclosureGroup(isExpanded: binding(for: item.id)) {
                        answer(item)
                    } label: {
                        Text(item.question)
                            .font(.body.weight(.semibold))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .disclosureGroupStyle(HelpDisclosureStyle())
                }
            }
            .padding(.horizontal, 4)
        }
    }

    private func answer(_ item: HelpContent.FAQ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.answer)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let link = item.link, let url = URL(string: link.url) {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    Label(link.title, systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(PBSmallButtonStyle(tint: .accentColor))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(id) },
            set: { isOpen in
                if isOpen { expanded.insert(id) } else { expanded.remove(id) }
            }
        )
    }
}

/// Numbered troubleshooting checklist.
struct HelpTroubleshootingCard: View {
    let onOpenSettings: () -> Void

    var body: some View {
        CGCard {
            ForEach(Array(HelpContent.troubleshooting.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(index + 1)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.accentColor.opacity(0.15)))
                    Text(step)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button {
                    if let url = URL(string: HelpContent.batterySettingsURL) { NSWorkspace.shared.open(url) }
                } label: {
                    Label("Battery Settings", systemImage: "arrow.up.forward.app")
                }
                .buttonStyle(PBSmallButtonStyle())
                Button(action: onOpenSettings) {
                    Label("Open ChargeGuard Settings", systemImage: "gearshape")
                }
                .buttonStyle(PBSmallButtonStyle(prominent: true))
            }
        }
    }
}

/// Where ChargeGuard keeps its files, with Copy / Reveal in Finder.
struct HelpFilesCard: View {
    /// When false (previews/snapshots) no file-system checks are made.
    let checkExistence: Bool

    var body: some View {
        CGCard {
            ForEach(Array(HelpContent.files.enumerated()), id: \.element.id) { index, file in
                if index > 0 { PBDivider() }
                row(file)
            }
            PBNote(text: "These files are owned by the system administrator (root) and written by the helper. Logs and history can be deleted at any time.",
                   symbol: "lock")
        }
    }

    private func row(_ file: HelpContent.FileLocation) -> some View {
        let exists = checkExistence ? PBFiles.exists(file.path) : true
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                label(file, exists: exists).frame(width: 180, alignment: .leading)
                PBCodeText(text: file.path)
                Spacer(minLength: 8)
                buttons(file)
            }
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    label(file, exists: exists)
                    PBCodeText(text: file.path)
                }
                Spacer(minLength: 8)
                buttons(file)
            }
        }
    }

    private func label(_ file: HelpContent.FileLocation, exists: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: file.symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
            Text(file.title).font(.callout.weight(.semibold))
            if !exists {
                Text("not created yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
    }

    private func buttons(_ file: HelpContent.FileLocation) -> some View {
        HStack(spacing: 6) {
            PBCopyButton(text: file.path)
            Button {
                PBFiles.reveal(file.path)
            } label: {
                Label("Reveal in Finder", systemImage: "folder")
            }
            .buttonStyle(PBSmallButtonStyle())
            .help("Show \(file.path) in Finder")
        }
    }
}
