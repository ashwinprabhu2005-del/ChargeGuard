import SwiftUI
import ChargeGuardShared

/// Automations > Schedule: time-based actions executed by the helper (even when the app is
/// closed). All edits go through `model.updateConfig { $0.schedules … }`.
public struct SchedulePage: View {
    @Bindable var model: AppModel
    @State private var draft: ScheduleDraft?
    @State private var pendingDelete: ScheduleEntry?

    /// `ChargeConfig.validated()` keeps at most this many entries.
    private let maximumSchedules = 50

    public init(model: AppModel) { self.model = model }

    /// Entries in time-of-day order (the stored order is irrelevant to the helper).
    private var sortedSchedules: [ScheduleEntry] {
        model.config.schedules.sorted { ($0.hour, $0.minute, $0.name) < ($1.hour, $1.minute, $1.name) }
    }

    private var canAdd: Bool { model.config.schedules.count < maximumSchedules }

    public var body: some View {
        PageScaffold {
            PBPageHeader(title: "Schedule",
                         subtitle: "Change the limit, top up, discharge or pause charging automatically.",
                         symbol: SidebarPage.schedule.symbol)

            HelperRequiredBanner(model: model)

            HStack(alignment: .center) {
                SectionHeader("Schedules", symbol: "clock",
                              help: "Each schedule runs once at its time on the selected days. With no days selected it runs every day.")
                if !model.config.schedules.isEmpty {
                    PillButton("Add Schedule", symbol: "plus.circle.fill", isActive: true) {
                        draft = .new()
                    }
                    .disabled(!canAdd)
                    .help(canAdd ? "Create a new schedule" : "You can have up to \(maximumSchedules) schedules")
                }
            }

            if model.config.schedules.isEmpty {
                ScheduleEmptyState { entry in draft = .new(entry) }
            } else {
                scheduleList
            }

            infoCard
        }
        .sheet(item: $draft) { current in
            ScheduleEditorSheet(draft: current, onSave: { entry in
                save(entry, isNew: current.isNew)
                draft = nil
            }, onCancel: { draft = nil })
        }
        .alert(deleteTitle, isPresented: deleteAlertShown, presenting: pendingDelete) { entry in
            Button("Delete", role: .destructive) { delete(entry) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This schedule will stop running. This can’t be undone.")
        }
    }

    // MARK: Sections

    private var scheduleList: some View {
        CGCard(padding: 8) {
            VStack(spacing: 0) {
                let entries = sortedSchedules
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 { PBDivider(leadingInset: 64).padding(.trailing, 12) }
                    ScheduleRow(entry: entry,
                                isEnabled: enabledBinding(for: entry.id),
                                onEdit: { draft = ScheduleDraft(entry: entry, isNew: false) },
                                onDuplicate: { duplicate(entry) },
                                onDelete: { pendingDelete = entry })
                }
            }
        }
    }

    private var infoCard: some View {
        CGCard {
            HStack(alignment: .top, spacing: 14) {
                PBIconTile(symbol: "gearshape.2.fill", tint: .secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("Runs in the background").font(.body.weight(.semibold))
                    Text("Schedules are stored with the ChargeGuard helper and run on their own — even when this app is closed or you are logged out. If your Mac is asleep or off at the scheduled time, the run happens when it wakes, up to \(Int((ScheduleEntry.catchUpWindow / 3600).rounded())) hours late — turn off “Run if missed” in a schedule to skip it instead.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.isHelperReady {
                        PBNote(text: "The helper is not running, so schedules won’t run until it is installed.",
                               symbol: "exclamationmark.triangle.fill", tint: .orange)
                            .padding(.top, 2)
                    }
                }
            }
        }
    }

    // MARK: Mutations

    private func enabledBinding(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { model.config.schedules.first(where: { $0.id == id })?.enabled ?? false },
            set: { value in
                model.updateConfig { config in
                    if let i = config.schedules.firstIndex(where: { $0.id == id }) { config.schedules[i].enabled = value }
                }
            }
        )
    }

    private func save(_ entry: ScheduleEntry, isNew: Bool) {
        model.updateConfig { config in
            if let i = config.schedules.firstIndex(where: { $0.id == entry.id }) {
                config.schedules[i] = entry
            } else if isNew {
                config.schedules.append(entry)
            }
        }
    }

    private func duplicate(_ entry: ScheduleEntry) {
        guard canAdd else { return }
        var copy = entry
        copy.id = UUID()
        if !entry.name.isEmpty { copy.name = entry.name + " copy" }
        model.updateConfig { config in
            let i = config.schedules.firstIndex(where: { $0.id == entry.id }).map { $0 + 1 } ?? config.schedules.endIndex
            config.schedules.insert(copy, at: i)
        }
    }

    private func delete(_ entry: ScheduleEntry) {
        model.updateConfig { config in config.schedules.removeAll { $0.id == entry.id } }
        pendingDelete = nil
    }

    // MARK: Delete confirmation

    private var deleteTitle: String {
        guard let entry = pendingDelete else { return "Delete schedule?" }
        let label = entry.name.isEmpty ? ScheduleFormat.actionDescription(entry) : entry.name
        return "Delete “\(label)”?"
    }

    private var deleteAlertShown: Binding<Bool> {
        Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } })
    }
}
