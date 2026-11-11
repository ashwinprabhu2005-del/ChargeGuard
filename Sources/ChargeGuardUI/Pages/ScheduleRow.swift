import SwiftUI
import ChargeGuardShared

/// One schedule in the list: action icon, time, name, action sentence, weekday chips,
/// hover buttons (duplicate / delete) and the enable switch. Clicking the row edits it.
struct ScheduleRow: View {
    let entry: ScheduleEntry
    @Binding var isEnabled: Bool
    let onEdit: () -> Void
    let onDuplicate: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    private var tint: Color { ScheduleFormat.tint(for: entry.action) }
    private var time: String { ScheduleFormat.time(hour: entry.hour, minute: entry.minute) }
    private var actionText: String { ScheduleFormat.actionDescription(entry) }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            wideLayout
            compactLayout
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(hovering ? 0.05 : 0))
        )
        .contentShape(Rectangle())
        .onTapGesture(perform: onEdit)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Edit…", systemImage: "pencil", action: onEdit)
            Button("Duplicate", systemImage: "plus.square.on.square", action: onDuplicate)
            Divider()
            Button("Delete", systemImage: "trash", role: .destructive, action: onDelete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(time), \(entry.name.isEmpty ? actionText : entry.name)")
        .accessibilityAction(named: "Edit", onEdit)
        .accessibilityAction(named: "Duplicate", onDuplicate)
        .accessibilityAction(named: "Delete", onDelete)
    }

    // MARK: Layouts

    private var wideLayout: some View {
        HStack(spacing: 14) {
            PBIconTile(symbol: ScheduleFormat.symbol(for: entry.action), tint: tint, size: 38)
            titleBlock
            Spacer(minLength: 16)
            ScheduleWeekdayChips(weekdays: entry.weekdays, tint: tint)
            hoverButtons
            enableSwitch
        }
        .opacity(entry.enabled ? 1 : 0.55)
    }

    private var compactLayout: some View {
        HStack(alignment: .top, spacing: 12) {
            PBIconTile(symbol: ScheduleFormat.symbol(for: entry.action), tint: tint, size: 38)
            VStack(alignment: .leading, spacing: 8) {
                titleBlock
                ScheduleWeekdayChips(weekdays: entry.weekdays, tint: tint)
            }
            Spacer(minLength: 8)
            hoverButtons
            enableSwitch
        }
        .opacity(entry.enabled ? 1 : 0.55)
    }

    // MARK: Pieces

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(time)
                    .font(.system(size: 19, weight: .semibold))
                    .monospacedDigit()
                if !entry.name.isEmpty {
                    Text(entry.name)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(maxWidth: 240, alignment: .leading)
                }
            }
            Text(actionText)
                .font(.callout.weight(.medium))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
    }

    private var hoverButtons: some View {
        HStack(spacing: 6) {
            PBIconButton(symbol: "plus.square.on.square", help: "Duplicate", action: onDuplicate)
            PBIconButton(symbol: "trash", help: "Delete", tint: .red, action: onDelete)
        }
        // Space stays reserved so the row does not shift when the buttons appear.
        .opacity(hovering ? 1 : 0)
        .allowsHitTesting(hovering)
        .accessibilityHidden(!hovering)
    }

    private var enableSwitch: some View {
        Toggle("Enabled", isOn: $isEnabled)
            .toggleStyle(.switch)
            .labelsHidden()
            .help(entry.enabled ? "Turn this schedule off" : "Turn this schedule on")
    }
}
