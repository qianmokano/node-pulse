import AppKit
import SwiftUI

enum PulseMetrics {
    /// The app icon's blue, for normal values. Gray is left to mean stale data.
    static let normal = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.40, green: 0.63, blue: 1.0, alpha: 1)
            : NSColor(srgbRed: 0.18, green: 0.42, blue: 0.93, alpha: 1)
    })
    static let stale = Color.gray
    /// For metrics without an alert setting.
    static let defaultAlertPercent: Double = 90

    /// All normal values share one color so that only a problem draws the eye:
    /// red from the alert threshold, orange within 10 points of it.
    static func thresholdColor(for percent: Double, alertAt: Double = defaultAlertPercent) -> Color {
        if percent >= alertAt { return .red }
        if percent >= alertAt - 10 { return .orange }
        return normal
    }

    /// Nil while the temperature is normal.
    static func temperatureColor(for tempC: Double) -> Color? {
        if tempC >= 90 { return .red }
        if tempC >= 80 { return .orange }
        return nil
    }
}

/// The user's alert thresholds, so that colors agree with notifications.
struct AlertThresholds: Equatable {
    var cpu = PulseMetrics.defaultAlertPercent
    var disk = PulseMetrics.defaultAlertPercent
}

extension EnvironmentValues {
    @Entry var alertThresholds = AlertThresholds()
    /// Set by `staleData(_:)`; charts then draw in gray.
    @Entry var isStaleData = false
}

/// The only text sizes in the app. Symbols are sized separately.
enum PulseTextSize: CGFloat {
    case caption = 10.5
    case body = 11.5
    case title = 13.5
}

extension Font {
    static func pulse(_ size: PulseTextSize, weight: Weight = .regular, design: Design = .default) -> Font {
        .system(size: size.rawValue, weight: weight, design: design)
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
                    .font(.pulse(.body, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.pulse(.body, weight: .medium))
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

/// Rows in a single card, separated by hairlines.
struct PulseListCard<Item: Identifiable, Row: View>: View {
    let items: [Item]
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        VStack(spacing: 0) {
            ForEach(items) { item in
                VStack(spacing: 0) {
                    if item.id != items.first?.id {
                        Divider().padding(.horizontal, 12)
                    }
                    row(item)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                }
            }
        }
        .padding(.vertical, 3)
        .pulseCardSurface(cornerMinimum: 14)
    }
}

struct PulseTagPill: View {
    let text: String
    var tint: Color = .secondary
    var prominent: Bool = false

    var body: some View {
        Text(text)
            .font(.pulse(.caption, weight: .semibold, design: .rounded))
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
