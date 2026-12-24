import NodePulseCore
import SwiftUI

struct ProcessesTabView: View {
    enum SortBy: CaseIterable, Identifiable {
        case cpu
        case memory
        var id: Self { self }

        var title: String {
            switch self {
            case .cpu: return String(localized: "按 CPU")
            case .memory: return String(localized: "按内存")
            }
        }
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
                    .font(.pulse(.body, weight: .semibold))
                Spacer()
                GlassSegmentedControl(
                    options: SortBy.allCases,
                    selection: $sortBy,
                    label: \.title,
                    compact: true
                )
            }

            if sorted.isEmpty {
                ContentUnavailableView("暂无进程数据", systemImage: "list.bullet.rectangle")
                    .padding(.vertical, 16)
            } else {
                PulseListCard(items: sorted) { proc in
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(proc.name)
                                    .font(.pulse(.body, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                Text("#\(proc.pid)")
                                    .font(.pulse(.caption))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Text(proc.user)
                                    .font(.pulse(.caption))
                                    .foregroundStyle(.secondary)
                            }
                            Text(proc.command)
                                .font(.pulse(.caption))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(String(format: "%.1f%%", proc.cpuPercent))
                                .font(.pulse(.body, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(proc.cpuPercent >= 80 ? .orange : .primary)
                            Text(MetricFormatting.bytes(proc.memoryBytes))
                                .font(.pulse(.caption, weight: .medium))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(.secondary)
                        }
                    }
                    .help(proc.command)
                }
            }
        }
    }
}
