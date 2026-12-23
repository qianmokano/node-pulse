import SwiftUI

struct MetricBarView: View {
    let label: String
    /// Nil shows only `detail`, for a value whose scale is unknown.
    let percent: Double?
    var detail: String? = nil
    var alertAt: Double = PulseMetrics.defaultAlertPercent

    @Environment(\.isStaleData) private var isStale

    private var clamped: Double {
        min(max(percent ?? 0, 0), 100)
    }

    private var barColor: Color {
        isStale ? PulseMetrics.stale : PulseMetrics.thresholdColor(for: clamped, alertAt: alertAt)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.pulse(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 2)
                Text(detail ?? String(format: "%.0f%%", clamped))
                    .font(.pulse(.caption, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.primary)
                    .fixedSize()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.085))
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [barColor.opacity(0.82), barColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(4, geo.size.width * clamped / 100))
                        .animation(.snappy(duration: 0.35), value: clamped)
                }
            }
            .frame(height: 5.5)
            .opacity(percent == nil ? 0 : 1)
        }
    }
}

struct MetricRingGauge: View {
    let title: String
    /// Nil if the value is unknown.
    let percent: Double?
    let subtitle: String
    var alertAt: Double = PulseMetrics.defaultAlertPercent

    @Environment(\.isStaleData) private var isStale

    private var clamped: Double { min(max(percent ?? 0, 0), 100) }
    private var ringColor: Color {
        isStale ? PulseMetrics.stale : PulseMetrics.thresholdColor(for: clamped, alertAt: alertAt)
    }

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.09), lineWidth: 5.5)
                Circle()
                    .trim(from: 0, to: clamped / 100)
                    .stroke(
                        AngularGradient(
                            colors: [ringColor.opacity(0.65), ringColor],
                            center: .center
                        ),
                        style: StrokeStyle(lineWidth: 5.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.snappy(duration: 0.4), value: clamped)

                Text(percent == nil ? "—" : String(format: "%.0f%%", clamped))
                    .font(.pulse(.body, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .frame(width: 48, height: 48)

            VStack(spacing: 1) {
                Text(title)
                    .font(.pulse(.caption, weight: .semibold))
                Text(subtitle)
                    .font(.pulse(.caption))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .pulseCardSurface(cornerMinimum: 14)
    }
}

struct StatusDotView: View {
    let isOnline: Bool
    let isConnecting: Bool

    private var dotColor: Color {
        isOnline ? .green : (isConnecting ? .orange : .red)
    }

    var body: some View {
        ZStack {
            if isOnline || isConnecting {
                Circle()
                    .fill(dotColor.opacity(0.28))
                    .frame(width: 13, height: 13)
            }
            Circle()
                .fill(dotColor)
                .frame(width: 7.5, height: 7.5)
        }
        .frame(width: 13, height: 13)
    }
}
