import NodePulseCore
import SwiftUI

struct DockerTabView: View {
    enum FilterMode: String, CaseIterable, Identifiable {
        case all = "全部"
        case running = "运行中"
        var id: String { rawValue }
    }

    let docker: DockerMetrics
    @State private var filterMode: FilterMode = .all

    private var filteredContainers: [DockerContainer] {
        filterMode == .running ? docker.containers.filter { $0.state == "running" } : docker.containers
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !docker.available {
                ContentUnavailableView {
                    Label("未检测到 Docker Daemon", systemImage: "shippingbox")
                } description: {
                    Text(docker.socket.map { "Socket: \($0)" } ?? "兼容 Linux Docker、Colima、OrbStack 与 Docker Desktop")
                }
                .padding(.vertical, 24)
                .pulseCardSurface(cornerMinimum: 14)
            } else {
                HStack(spacing: 6) {
                    PulseTagPill(text: "运行 \(docker.runningCount)", tint: .green)
                    PulseTagPill(text: "停止 \(docker.stoppedCount)", tint: .secondary)
                    if docker.unhealthyCount > 0 {
                        PulseTagPill(text: "异常 \(docker.unhealthyCount)", tint: .red)
                    }
                    Spacer()
                    GlassSegmentedControl(
                        options: FilterMode.allCases,
                        selection: $filterMode,
                        label: \.rawValue,
                        compact: true
                    )
                }

                if filteredContainers.isEmpty {
                    ContentUnavailableView("无匹配容器", systemImage: "tray")
                        .padding(.vertical, 16)
                } else {
                    ForEach(filteredContainers) { container in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(containerColor(container))
                                    .frame(width: 7.5, height: 7.5)
                                Text(container.name)
                                    .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                                    .lineLimit(1)
                                Spacer()
                                if let health = container.health {
                                    PulseTagPill(
                                        text: health,
                                        tint: health == "healthy" ? .green : .red
                                    )
                                }
                            }

                            Text("\(container.image) · \(container.statusText)")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)

                            if container.state == "running",
                               (container.cpuPercent != nil || container.memoryUsedBytes != nil) {
                                HStack(spacing: 12) {
                                    if let cpu = container.cpuPercent {
                                        Label(String(format: "CPU %.1f%%", cpu), systemImage: "cpu")
                                    }
                                    if let mem = container.memoryUsedBytes {
                                        if let lim = container.memoryLimitBytes, lim > 0 {
                                            Label("RAM \(MetricFormatting.bytes(mem)) / \(MetricFormatting.bytes(lim))", systemImage: "memorychip")
                                        } else {
                                            Label("RAM \(MetricFormatting.bytes(mem))", systemImage: "memorychip")
                                        }
                                    }
                                    Spacer()
                                }
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .foregroundStyle(.primary.opacity(0.86))
                            }
                        }
                        .padding(10)
                        .pulseCardSurface(isOffline: container.health == "unhealthy", cornerMinimum: 13)
                    }
                }
            }
        }
    }

    private func containerColor(_ c: DockerContainer) -> Color {
        if c.health == "unhealthy" { return .red }
        if c.state == "running" { return .green }
        if c.state == "restarting" { return .orange }
        return .secondary
    }
}
