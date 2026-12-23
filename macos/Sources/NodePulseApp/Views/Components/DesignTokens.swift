import AppKit
import SwiftUI

enum PulseMetrics {
    /// Normal values stay neutral so that only a problem draws the eye.
    static func thresholdColor(for percent: Double) -> Color {
        if percent >= 88 { return .red }
        if percent >= 72 { return .orange }
        return .primary.opacity(0.55)
    }

    static func temperatureColor(for tempC: Double) -> Color {
        if tempC >= 85 { return .red }
        if tempC >= 70 { return .orange }
        return .green
    }
}

/// Content-layer concentric card surface aligned with macOS 26/27 HIG:
/// Uses an adaptive material surface so cards cleanly separate from translucent
/// MenuBarExtra Liquid Glass popovers over both light and dark wallpapers.
struct PulseCardModifier: ViewModifier {
    var isHovered: Bool = false
    var isOffline: Bool = false
    var cornerMinimum: CGFloat = 14

    private var shape: ConcentricRectangle {
        ConcentricRectangle(corners: .concentric(minimum: .fixed(cornerMinimum)), isUniform: true)
    }

    func body(content: Content) -> some View {
        content
            .background {
                shape
                    .fill(.regularMaterial)
                    .overlay {
                        shape.fill(
                            isHovered
                                ? Color(nsColor: .controlBackgroundColor).opacity(0.45)
                                : Color(nsColor: .controlBackgroundColor).opacity(0.28)
                        )
                    }
            }
            .overlay {
                shape
                    .stroke(borderStyle, lineWidth: isOffline || isHovered ? 1.1 : 0.75)
            }
            .clipShape(shape)
            .shadow(color: Color.black.opacity(isHovered ? 0.14 : 0.08), radius: isHovered ? 6 : 3, y: 1)
            .animation(.snappy(duration: 0.2), value: isHovered)
    }

    private var borderStyle: AnyShapeStyle {
        if isOffline {
            return AnyShapeStyle(Color.red.opacity(0.55))
        }
        if isHovered {
            return AnyShapeStyle(Color.primary.opacity(0.24))
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [Color.white.opacity(0.32), Color.primary.opacity(0.1)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}

extension View {
    func pulseCardSurface(
        isHovered: Bool = false,
        isOffline: Bool = false,
        cornerMinimum: CGFloat = 14
    ) -> some View {
        modifier(PulseCardModifier(isHovered: isHovered, isOffline: isOffline, cornerMinimum: cornerMinimum))
    }
}

struct PulseSectionCard<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.system(size: 11, weight: .medium))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(.secondary)
                }
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pulseCardSurface(cornerMinimum: 14)
    }
}

struct PulseTagPill: View {
    let text: String
    var tint: Color = .secondary
    var prominent: Bool = false

    var body: some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(
                prominent ? tint.opacity(0.85) : tint.opacity(0.22),
                in: Capsule()
            )
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .overlay {
                if !prominent {
                    Capsule()
                        .stroke(tint.opacity(0.35), lineWidth: 0.6)
                }
            }
    }
}
