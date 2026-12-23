import SwiftUI

/// Fluid Liquid Glass segmented control utilizing `GlassEffectContainer` and `glassEffectID`
/// for macOS 26/27 morphing selection pills with crisp foreground contrast.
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
                        withAnimation(.snappy(duration: 0.26, extraBounce: 0.06)) {
                            selection = option
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if let iconName = icon?(option) {
                                Image(systemName: iconName)
                                    .font(.system(size: compact ? 9.5 : 10.5, weight: .semibold))
                            }
                            Text(label(option))
                                .font(.pulse(compact ? .caption : .body, weight: isSelected ? .semibold : .medium))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, compact ? 9 : 6)
                        .padding(.vertical, compact ? 4.5 : 6)
                        .frame(maxWidth: compact ? nil : .infinity)
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.68))
                        .contentShape(Capsule())
                        .modifier(SelectedGlassModifier(isSelected: isSelected, namespace: glassNamespace))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Color.primary.opacity(0.12), in: Capsule())
        }
    }
}

private struct SelectedGlassModifier: ViewModifier {
    let isSelected: Bool
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if isSelected {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("selectedSegment", in: namespace)
        } else {
            content
        }
    }
}
