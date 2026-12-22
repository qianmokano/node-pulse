import Charts
import NodePulseCore
import SwiftUI

struct SparklineView: View {
    let points: [HistoryPoint]
    let valueKeyPath: KeyPath<HistoryPoint, Double>
    var tint: Color = .accentColor
    var height: CGFloat = 28

    var body: some View {
        if points.count < 2 {
            RoundedRectangle(cornerRadius: 4)
                .fill(Color.primary.opacity(0.04))
                .frame(height: height)
                .overlay {
                    Text("采样中…")
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                }
        } else {
            Chart(Array(points.enumerated()), id: \.offset) { idx, point in
                let val = min(max(point[keyPath: valueKeyPath], 0), 100)
                AreaMark(
                    x: .value("T", idx),
                    y: .value("V", val)
                )
                .interpolationMethod(.catmullRom)
                .foregroundStyle(
                    LinearGradient(
                        colors: [tint.opacity(0.28), tint.opacity(0.02)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                LineMark(
                    x: .value("T", idx),
                    y: .value("V", val)
                )
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 1.5))
                .foregroundStyle(tint)
            }
            .chartXAxis(.hidden)
            .chartYAxis(.hidden)
            .chartYScale(domain: 0...100)
            .frame(height: height)
        }
    }
}
