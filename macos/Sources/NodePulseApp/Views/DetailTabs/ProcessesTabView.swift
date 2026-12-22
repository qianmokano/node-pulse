import NodePulseCore
import SwiftUI

struct ProcessesTabView: View {
    enum SortBy: String, CaseIterable, Identifiable {
        case cpu = "按 CPU"
        case memory = "按内存"
        var id: String { rawValue }
    }

    let processes: [ProcessMetrics]
    @State private var sortBy: SortBy = .cpu

    private var sorted: [ProcessMetrics] {
        switch sortBy {
        case .cpu:
            return processes.sorted {
                if $0.cpuPercent != $1.cpuPercent { return $0.cpuPercent > $1.cpuPercent }
                return $0.memoryBytes > $1.memoryBytes
            }
        case .memory:
            return processes.sorted {
                if $0.memoryBytes != $1.memoryBytes { return $0.memoryBytes > $1.memoryBytes }
                return $0.cpuPercent > $1.cpuPercent
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Top 进程（\(processes.count)）")
                    .font(.system(size: 11.5, weight: .semibold))
                Spacer()
                GlassSegmentedControl(
                    options: SortBy.allCases,
                    selection: $sortBy,
                    label: \.rawValue,
                    compact: true
                )
            }

            if sorted.isEmpty {
                ContentUnavailableView("暂无进程数据", systemImage: "list.bullet.rectangle")
                    .padding(.vertical, 16)
            } else {
                ForEach(sorted) { proc in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(proc.name)
                                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                Text("#\(proc.pid)")
                                    .font(.system(size: 9.5))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                Text(proc.user)
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(.secondary)
                            }
                            Text(proc.command)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(String(format: "%.1f%%", proc.cpuPercent))
                                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(proc.cpuPercent >= 80 ? .orange : .primary)
                            Text(MetricFormatting.bytes(proc.memoryBytes))
                                .font(.system(size: 9.5, weight: .medium))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .pulseCardSurface(cornerMinimum: 12)
                    .help(proc.command)
                }
            }
        }
    }
}
