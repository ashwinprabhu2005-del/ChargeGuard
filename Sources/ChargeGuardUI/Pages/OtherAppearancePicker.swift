import SwiftUI
import ChargeGuardShared

/// Three round swatches (System / Light / Dark); the selected one is ringed and labelled.
struct OtherAppearancePicker: View {
    @Binding var selection: AppearanceMode

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            ForEach(AppearanceMode.allCases) { mode in
                let selected = selection == mode
                Button { selection = mode } label: {
                    VStack(spacing: 7) {
                        OtherAppearanceSwatch(mode: mode)
                            .frame(width: 38, height: 38)
                            .padding(3)
                            .overlay(
                                Circle().strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 2.5)
                            )
                        // Only the selected swatch is labelled; the space is kept so nothing jumps.
                        Text(mode.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .opacity(selected ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode.title)
                .accessibilityLabel("\(mode.title) appearance")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}

/// The circle artwork for one appearance mode.
private struct OtherAppearanceSwatch: View {
    let mode: AppearanceMode

    private let light = Color(white: 0.97)
    private let dark = Color(white: 0.16)

    var body: some View {
        ZStack {
            switch mode {
            case .light:
                Circle().fill(light)
            case .dark:
                Circle().fill(dark)
            case .system:
                // Half light, half dark — split vertically.
                Circle().fill(light)
                Rectangle().fill(dark)
                    .frame(width: 19)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .clipShape(Circle())
            }
        }
        .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
    }
}
