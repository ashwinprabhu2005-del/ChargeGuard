import SwiftUI
import ChargeGuardShared

/// Pure rules for the popover's limit presets (`AppPreferences.limitPresets`):
/// 3–6 unique values, each 20…100, edited in steps of 5.
enum PopoverPresetRules {
    static let range = CGConstants.minimumChargeLimit...CGConstants.maximumChargeLimit
    static let step = 5
    static let minCount = 3
    static let maxCount = 6
    static let defaults = AppPreferences().limitPresets

    /// Clamps, removes duplicates (keeping the first), caps at `maxCount` and tops up to
    /// `minCount` from the defaults. Order is preserved.
    static func normalized(_ values: [Int]) -> [Int] {
        var result: [Int] = []
        for value in values.map(clamp) where !result.contains(value) && result.count < maxCount {
            result.append(value)
        }
        for value in defaults where result.count < minCount && !result.contains(value) {
            result.append(value)
        }
        return result
    }

    /// Moves the preset at `index` one step up (`direction > 0`) or down, skipping values
    /// already used by other presets. Returns the list unchanged when there is no room.
    static func adjusting(_ values: [Int], at index: Int, direction: Int) -> [Int] {
        var list = normalized(values)
        guard list.indices.contains(index), direction != 0 else { return list }
        let others = Set(list.enumerated().filter { $0.offset != index }.map(\.element))
        var candidate = list[index]
        repeat {
            candidate = direction > 0 ? nextStepUp(candidate) : nextStepDown(candidate)
        } while others.contains(candidate) && range.contains(candidate)
        guard range.contains(candidate) else { return list }
        list[index] = candidate
        return list
    }

    /// Adds the free multiple of `step` closest to `preferred` (usually the current limit).
    static func adding(_ values: [Int], preferred: Int) -> [Int] {
        var list = normalized(values)
        guard list.count < maxCount else { return list }
        let candidates = stride(from: range.lowerBound, through: range.upperBound, by: step)
            .sorted { abs($0 - preferred) < abs($1 - preferred) || (abs($0 - preferred) == abs($1 - preferred) && $0 > $1) }
        if let free = candidates.first(where: { !list.contains($0) }) { list.append(free) }
        return list
    }

    static func removing(_ values: [Int], at index: Int) -> [Int] {
        var list = normalized(values)
        guard list.count > minCount, list.indices.contains(index) else { return list }
        list.remove(at: index)
        return list
    }

    static func sorted(_ values: [Int]) -> [Int] { normalized(values).sorted() }

    private static func clamp(_ value: Int) -> Int { min(max(value, range.lowerBound), range.upperBound) }

    /// 67 → 70, 70 → 75 (snaps to the step grid).
    private static func nextStepUp(_ value: Int) -> Int { (value / step + 1) * step }
    /// 67 → 65, 70 → 65.
    private static func nextStepDown(_ value: Int) -> Int { ((value + step - 1) / step - 1) * step }
}

/// Editor for the popover's preset chips.
struct PopoverSettingsPresetEditor: View {
    @Bindable var model: AppModel

    private var presets: [Int] { PopoverPresetRules.normalized(model.prefs.limitPresets) }
    private let columns = [GridItem(.adaptive(minimum: 92, maximum: 140), spacing: 10)]

    var body: some View {
        CGCard {
            Text("Quick-pick limits shown as chips under the slider. Keep between \(PopoverPresetRules.minCount) and \(PopoverPresetRules.maxCount) values.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                ForEach(Array(presets.enumerated()), id: \.offset) { index, value in
                    tile(index: index, value: value)
                }
            }

            HStack(spacing: 8) {
                Button {
                    apply(PopoverPresetRules.adding(presets, preferred: model.config.chargeLimit))
                } label: {
                    Label("Add Preset", systemImage: "plus")
                }
                .disabled(presets.count >= PopoverPresetRules.maxCount)

                Button {
                    apply(PopoverPresetRules.sorted(presets))
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
                .disabled(presets == presets.sorted())

                Spacer(minLength: 8)

                Button {
                    apply(PopoverPresetRules.defaults)
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                }
                .disabled(presets == PopoverPresetRules.defaults)
            }
            .buttonStyle(PBSmallButtonStyle())

            if !model.prefs.popoverShowPresets {
                PBNote(text: "Presets are hidden in the popover. Turn on “Limit Presets” to show them.",
                       symbol: "eye.slash")
            }
        }
    }

    private func tile(index: Int, value: Int) -> some View {
        let isCurrentLimit = value == model.config.chargeLimit
        return VStack(spacing: 6) {
            Text("\(value)%")
                .font(.system(size: 20, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(isCurrentLimit ? Color.accentColor : Color.primary)
            HStack(spacing: 6) {
                stepButton("minus", help: "Lower this preset") {
                    apply(PopoverPresetRules.adjusting(presets, at: index, direction: -1))
                }
                stepButton("plus", help: "Raise this preset") {
                    apply(PopoverPresetRules.adjusting(presets, at: index, direction: 1))
                }
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.primary.opacity(0.05))
        )
        .overlay(alignment: .topTrailing) {
            if presets.count > PopoverPresetRules.minCount {
                Button {
                    apply(PopoverPresetRules.removing(presets, at: index))
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .padding(6)
                .help("Remove \(value)%")
                .accessibilityLabel("Remove \(value)% preset")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preset \(value)%")
    }

    private func stepButton(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 22)
                .background(Capsule().fill(Color.primary.opacity(0.09)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func apply(_ values: [Int]) {
        let normalized = PopoverPresetRules.normalized(values)
        if model.prefs.limitPresets != normalized { model.prefs.limitPresets = normalized }
    }
}
