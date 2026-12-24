import SwiftUI

/// Fluid Liquid Glass segmented control utilizing `GlassEffectContainer` and `glassEffectID`
/// for macOS 26/27 morphing selection pills with crisp foreground contrast.
struct GlassSegmentedControl<Option: Hashable & Identifiable>: View {
    let options: [Option]
    @Binding var selection: Option
    let label: (Option) -> String
    var icon: ((Option) -> String)? = nil
    var compact: Bool = false
    /// Set when content scrolls under the control. The track is then glass, which blurs that content.
    var floating: Bool = false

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
                        .modifier(SelectedSegmentModifier(isSelected: isSelected, floating: floating, namespace: glassNamespace))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .modifier(SegmentTrackModifier(floating: floating))
        }
    }
}

private struct SegmentTrackModifier: ViewModifier {
    let floating: Bool

    func body(content: Content) -> some View {
        if floating {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content.background(Color.primary.opacity(0.12), in: Capsule())
        }
    }
}

private struct SelectedSegmentModifier: ViewModifier {
    let isSelected: Bool
    let floating: Bool
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if isSelected, floating {
            // The track is already glass, so the selection is a plain fill.
            content.background {
                Capsule()
                    .fill(Color.primary.opacity(0.14))
                    .matchedGeometryEffect(id: "selectedSegment", in: namespace)
            }
        } else if isSelected {
            content
                .glassEffect(.regular.interactive(), in: .capsule)
                .glassEffectID("selectedSegment", in: namespace)
        } else {
            content
        }
    }
}
