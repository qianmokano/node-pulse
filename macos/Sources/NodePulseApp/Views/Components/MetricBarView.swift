import SwiftUI

struct MetricBarView: View {
    let label: String
    let percent: Double
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(detail ?? String(format: "%.0f%%", percent))
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.08))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(2, geo.size.width * min(max(percent, 0), 100) / 100))
                }
            }
            .frame(height: 5)
        }
    }

    private var barColor: Color {
        if percent >= 88 { return .red }
        if percent >= 72 { return .orange }
        return .green
    }
}

struct StatusDotView: View {
    let isOnline: Bool
    let isConnecting: Bool

    var body: some View {
        Circle()
            .fill(isOnline ? Color.green : (isConnecting ? Color.orange : Color.red))
            .frame(width: 8, height: 8)
    }
}
