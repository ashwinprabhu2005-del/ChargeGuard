import SwiftUI
import ChargeGuardShared

/// What the editor sheet is working on: a copy of an entry plus whether it is new.
struct ScheduleDraft: Identifiable {
    var entry: ScheduleEntry
    var isNew: Bool
    var id: UUID { entry.id }

    static func new(_ entry: ScheduleEntry = ScheduleEntry()) -> ScheduleDraft {
        ScheduleDraft(entry: entry, isNew: true)
    }
}

/// Sheet for creating or editing a schedule. Works on a local copy; nothing is written to
/// the config until Save.
struct ScheduleEditorSheet: View {
    let isNew: Bool
    let onSave: (ScheduleEntry) -> Void
    let onCancel: () -> Void

    @State private var entry: ScheduleEntry

    init(draft: ScheduleDraft, onSave: @escaping (ScheduleEntry) -> Void, onCancel: @escaping () -> Void) {
        self.isNew = draft.isNew
        self.onSave = onSave
        self.onCancel = onCancel
        _entry = State(initialValue: draft.entry)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Form {
                Section {
                    TextField("Name", text: $entry.name, prompt: Text("Optional — e.g. Before work"))
                    DatePicker("Time", selection: timeBinding, displayedComponents: .hourAndMinute)
                }
                Section("Repeat") {
                    VStack(alignment: .leading, spacing: 12) {
                        ScheduleWeekdayPicker(selection: $entry.weekdays)
                        HStack(spacing: 8) {
                            repeatPreset("Every day", days: [])
                            repeatPreset("Weekdays", days: ScheduleFormat.weekdays)
                            repeatPreset("Weekends", days: ScheduleFormat.weekend)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Section("Action") {
                    Picker("Action", selection: $entry.action) {
                        ForEach(ScheduleActionKind.allCases) { action in
                            Label(action.title, systemImage: ScheduleFormat.symbol(for: action)).tag(action)
                        }
                    }
                    if entry.action.usesValue { valueStepper }
                }
                Section {
                    Toggle(isOn: $entry.runIfMissed) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Run if missed")
                            Text("If the Mac is asleep or off at this time, run when it wakes — up to \(catchUpHours) hours late.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            // One continuous sheet background instead of a separate grouped-form band.
            .scrollContentBackground(.hidden)

            PBNote(text: summary, symbol: "calendar")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.bottom, 14)

            Divider()
            footer
        }
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: entry.action) { oldAction, newAction in
            // Switching between "limit %" and "minutes" must not carry a meaningless value over.
            if newAction.usesValue, oldAction != newAction {
                entry.value = ScheduleFormat.defaultValue(for: newAction)
            }
        }
    }

    // MARK: Pieces

    private var header: some View {
        HStack(spacing: 12) {
            PBIconTile(symbol: ScheduleFormat.symbol(for: entry.action), tint: ScheduleFormat.tint(for: entry.action))
            VStack(alignment: .leading, spacing: 2) {
                Text(isNew ? "New Schedule" : "Edit Schedule").font(.title3.weight(.semibold))
                Text("Runs in the background helper at the chosen time.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
    }

    private var valueStepper: some View {
        let config = ScheduleFormat.valueRange(for: entry.action)
        return Stepper(value: valueBinding(config.range), in: config.range, step: config.step) {
            HStack {
                Text(entry.action == .setLimit ? "Charge limit" : "Pause for")
                Spacer()
                Text(ScheduleFormat.valueText(for: entry.action, value: entry.value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func repeatPreset(_ title: String, days: Set<Int>) -> some View {
        let selected = days.isEmpty ? ScheduleFormat.isEveryDay(entry.weekdays) : entry.weekdays == days
        return Button(title) { entry.weekdays = days }
            .buttonStyle(PBSmallButtonStyle(tint: selected ? .accentColor : .primary))
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button(isNew ? "Add Schedule" : "Save") { onSave(normalized) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .controlSize(.large)
        .padding(16)
    }

    // MARK: Values

    private var catchUpHours: Int { Int((ScheduleEntry.catchUpWindow / 3600).rounded()) }

    /// Trimmed name, "every day" stored as an empty set, values clamped.
    private var normalized: ScheduleEntry {
        var e = entry
        e.name = e.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if e.weekdays == ScheduleFormat.allDays { e.weekdays = [] }
        if !e.action.usesValue { e.value = 0 }
        return e.validated()
    }

    private var summary: String {
        let time = ScheduleFormat.time(hour: entry.hour, minute: entry.minute)
        let action = ScheduleFormat.actionDescription(entry.action, value: entry.value)
        return "\(ScheduleFormat.daysPhrase(entry.weekdays)) at \(time): \(action.prefix(1).lowercased() + action.dropFirst())."
    }

    private var timeBinding: Binding<Date> {
        Binding(
            get: { ScheduleFormat.date(hour: entry.hour, minute: entry.minute) },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                entry.hour = parts.hour ?? entry.hour
                entry.minute = parts.minute ?? entry.minute
            }
        )
    }

    private func valueBinding(_ range: ClosedRange<Int>) -> Binding<Int> {
        Binding(
            get: { min(max(entry.value, range.lowerBound), range.upperBound) },
            set: { entry.value = $0 }
        )
    }
}

/// The editor sheet for an existing entry, for offscreen snapshots (`ui-snapshots`).
public enum ScheduleEditorSnapshot {
    @MainActor
    public static func view(entry: ScheduleEntry) -> some View {
        ScheduleEditorSheet(draft: ScheduleDraft(entry: entry, isNew: false), onSave: { _ in }, onCancel: {})
    }
}
