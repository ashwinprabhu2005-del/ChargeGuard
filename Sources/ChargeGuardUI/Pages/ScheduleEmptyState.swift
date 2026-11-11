import SwiftUI
import ChargeGuardShared

/// Shown when there are no schedules: explanation plus a few ready-made starting points
/// that open the editor pre-filled.
struct ScheduleEmptyState: View {
    let onAdd: (ScheduleEntry) -> Void

    /// Suggested starting points. Each opens the editor, nothing is saved until the user
    /// confirms.
    static let templates: [(title: String, entry: ScheduleEntry)] = [
        ("Top up on weekday mornings",
         ScheduleEntry(weekdays: ScheduleFormat.weekdays, hour: 7, minute: 0, action: .topUp, value: 0,
                       name: "Weekday top up")),
        ("Lower the limit at night",
         ScheduleEntry(weekdays: [], hour: 22, minute: 0, action: .setLimit, value: 60, name: "Night limit")),
        ("Raise the limit in the morning",
         ScheduleEntry(weekdays: [], hour: 6, minute: 30, action: .setLimit, value: 80, name: "Morning limit")),
    ]

    var body: some View {
        CGCard(padding: 28) {
            VStack(spacing: 14) {
                Image(systemName: "calendar.badge.plus")
                    .font(.system(size: 40, weight: .regular))
                    .foregroundStyle(Color.accentColor)
                    .symbolRenderingMode(.hierarchical)
                Text("No schedules yet").font(.title3.weight(.semibold))
                Text("Change the charge limit, top up, discharge or pause charging automatically at the times you choose.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
                    .fixedSize(horizontal: false, vertical: true)
                PillButton("Add Schedule", symbol: "plus.circle.fill", isActive: true) {
                    onAdd(ScheduleEntry())
                }
                .padding(.top, 4)

                VStack(spacing: 8) {
                    Text("Or start from an idea")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    HStack(spacing: 8) {
                        ForEach(Self.templates.indices, id: \.self) { index in
                            let template = Self.templates[index]
                            Button {
                                var entry = template.entry
                                entry.id = UUID()
                                onAdd(entry)
                            } label: {
                                Label(template.title, systemImage: ScheduleFormat.symbol(for: template.entry.action))
                            }
                            .buttonStyle(PBSmallButtonStyle())
                        }
                    }
                }
                .padding(.top, 10)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
