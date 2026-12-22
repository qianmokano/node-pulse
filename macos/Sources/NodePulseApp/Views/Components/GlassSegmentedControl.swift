import SwiftUI

/// Fluid Liquid Glass segmented control utilizing `GlassEffectContainer` and `glassEffectID`
/// for macOS 26/27 morphing selection pills.
struct GlassSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var icon: ((Option) -> String)? = nil
    var compact: Bool = false

    @Namespace private var glassNamespace

    var body: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 3) {
                ForEach(options) { option in
                    let isSelected = option == selection
                    Button {
                        withAnimation(.snappy(duration: 0.28, extraBounce: 0.08)) {
                            selection = option
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if let iconName = icon?(option) {
                                Image(systemName: iconName)
                                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                            }
                            Text(label(option))
                                .font(.system(size: compact ? 10 : 11, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, compact ? 8 : 10)
                        .padding(.vertical, compact ? 4 : 6)
                        .frame(maxWidth: compact ? nil : .infinity)
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .background {
                        if isSelected {
                            Capsule()
                                .fill(Color.clear)
                                .glassEffect(.regular.interactive(), in: .capsule)
                                .glassEffectID("selectedSegment", in: glassNamespace)
                        }
                    }
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.06), in: Capsule())
        }
    }
}
