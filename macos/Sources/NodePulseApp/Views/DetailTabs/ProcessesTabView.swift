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
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Top 进程（\(processes.count)）")
                    .font(.system(size: 11, weight: .semibold))
                Spacer()
                Picker("", selection: $sortBy) {
                    ForEach(SortBy.allCases) { opt in
                        Text(opt.rawValue).tag(opt)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 130)
                .controlSize(.small)
            }

            if sorted.isEmpty {
                Text("暂无进程数据")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(sorted) { proc in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(proc.name)
                                    .font(.system(size: 11, weight: .semibold))
                                    .lineLimit(1)
                                Text("#\(proc.pid)")
                                    .font(.system(size: 9))
                                    .monospacedDigit()
                                    .foregroundStyle(.tertiary)
                                Text(proc.user)
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
                            }
                            Text(proc.command)
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(String(format: "%.1f%%", proc.cpuPercent))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(proc.cpuPercent >= 80 ? .orange : .primary)
                            Text(MetricFormatting.bytes(proc.memoryBytes))
                                .font(.system(size: 9))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                    .help(proc.command)
                }
            }
        }
    }
}
