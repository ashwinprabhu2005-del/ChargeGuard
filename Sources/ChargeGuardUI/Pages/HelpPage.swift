import SwiftUI
import ChargeGuardShared

/// Help (? button): searchable FAQ, troubleshooting checklist and file locations.
public struct HelpPage: View {
    @Bindable var model: AppModel
    @State private var query = ""
    @State private var expanded: Set<String> = []

    public init(model: AppModel) { self.model = model }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Categories with only the questions matching the search (empty categories dropped).
    private var filtered: [(category: HelpContent.Category, items: [HelpContent.FAQ])] {
        HelpContent.categories.compactMap { category in
            let items = category.items.filter { $0.matches(trimmedQuery) }
            return items.isEmpty ? nil : (category, items)
        }
    }

    public var body: some View {
        PageScaffold {
            PBPageHeader(title: "Help",
                         subtitle: "Answers to common questions, troubleshooting and where files live.",
                         symbol: SidebarPage.help.symbol)

            HelpSearchField(text: $query)

            SectionHeader("Frequently Asked Questions", symbol: "questionmark.bubble")
            let results = filtered
            if results.isEmpty {
                CGCard {
                    VStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 26))
                            .foregroundStyle(.secondary)
                        Text("No answers for “\(trimmedQuery)”").font(.body.weight(.semibold))
                        Text("Try a shorter word, such as “limit”, “sleep” or “discharge”.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
            } else {
                ForEach(results, id: \.category.id) { result in
                    HelpCategoryCard(category: result.category, items: result.items, expanded: $expanded)
                }
            }

            if trimmedQuery.isEmpty {
                SectionHeader("Troubleshooting", symbol: "wrench.and.screwdriver")
                HelpTroubleshootingCard { model.selectedPage = .settings }

                SectionHeader("Files & Logs", symbol: "folder",
                              help: "Paths can be changed for testing with the CHARGEGUARD_SUPPORT_DIR, CHARGEGUARD_LOG_DIR and CHARGEGUARD_SOCKET environment variables.")
                HelpFilesCard(checkExistence: !model.isPreview)
            }
        }
        .onChange(of: trimmedQuery) { _, newQuery in
            // While searching, open every matching answer; clearing the search collapses them.
            expanded = newQuery.isEmpty ? [] : Set(filtered.flatMap { $0.items.map(\.id) })
        }
    }
}
