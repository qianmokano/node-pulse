import NodePulseCore
import SwiftUI

struct MenuBarLabelView: View {
    let appState: AppState

    var body: some View {
        HStack(spacing: 4) {
            if appState.overallHealth == .critical {
                Image(systemName: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.hierarchical)
                    .imageScale(.medium)
                    .accessibilityLabel("NodePulse 严重告警")
            } else {
                Image(nsImage: NodePulseMark.templateImage)
                    .accessibilityLabel("NodePulse")
            }

            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)

            if appState.settings.menuBarDisplayMode == .pinnedSummary,
               let node = appState.pinnedNode,
               let summary = appState.runtimeStates[node.id]?.effectiveSummary {
                Text("\(shortName(node.name)) \(Int(summary.cpuPercent.rounded()))%·\(Int(summary.memoryPercent.rounded()))%")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
        }
    }

    private var statusColor: Color {
        switch appState.overallHealth {
        case .empty: return .secondary
        case .healthy: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    private func shortName(_ name: String) -> String {
        name.count > 8 ? String(name.prefix(8)) : name
    }
}
