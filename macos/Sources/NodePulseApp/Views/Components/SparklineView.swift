import Charts
import NodePulseCore
import SwiftUI

struct SparklineView: View {
    let points: [HistoryPoint]
    let valueKeyPath: KeyPath<HistoryPoint, Double>
    var tint: Color = .accentColor
    var height: CGFloat = 32
    var showLiveDot: Bool = true
    /// Scales the axis to the recent peak instead of 0–100%.
    var fitsToPeak: Bool = false

    @Environment(\.isStaleData) private var isStale

    private var lineColor: Color { isStale ? PulseMetrics.stale : tint }

    /// The floor keeps idle noise from looking like real load.
    private var upperBound: Double {
        guard fitsToPeak else { return 100 }
        let peak = points.map { $0[keyPath: valueKeyPath] }.max() ?? 0
        return min(100, max(20, peak * 1.2))
    }

    var body: some View {
        if points.count < 2 {
            ConcentricRectangle(corners: .concentric(minimum: .fixed(8)), isUniform: true)
                .fill(Color.primary.opacity(0.04))
                .frame(height: height)
                .overlay {
                    Text("采样中…")
                        .font(.pulse(.caption, weight: .medium))
                        .foregroundStyle(.secondary)
                }
        } else {
            let indexed = Array(points.enumerated())
            Chart {
                ForEach(indexed, id: \.offset) { idx, point in
                    let val = min(max(point[keyPath: valueKeyPath], 0), 100)
                    AreaMark(
                        x: .value("T", idx),
                        y: .value("V", val)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [lineColor.opacity(0.32), lineColor.opacity(0.01)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("T", idx),
                        y: .value("V", val)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
                    .foregroundStyle(lineColor)
                }

                if showLiveDot, let last = indexed.last {
                    let lastVal = min(max(last.element[keyPath: valueKeyPath], 0), 100)
                    PointMark(
                        x: .value("T", last.offset),
                        y: .value("V", lastVal)
                    )
                    .symbolSize(18)
                    .foregroundStyle(lineColor)
                }
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: 0...upperBound)
            .frame(height: height)
        }
    }
}
