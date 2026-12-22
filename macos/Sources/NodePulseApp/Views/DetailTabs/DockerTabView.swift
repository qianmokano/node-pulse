import NodePulseCore
import SwiftUI

struct DockerTabView: View {
    let docker: DockerMetrics
    @State private var onlyRunning = false

    private var filteredContainers: [DockerContainer] {
        onlyRunning ? docker.containers.filter { $0.state == "running" } : docker.containers
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !docker.available {
                VStack(spacing: 8) {
                    Image(systemName: "shippingbox")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("未检测到运行中的 Docker Daemon")
                        .font(.subheadline)
                    if let sock = docker.socket {
                        Text("Socket: \(sock)")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                HStack(spacing: 10) {
                    statBadge("运行 \(docker.runningCount)", color: .green)
                    statBadge("停止 \(docker.stoppedCount)", color: .secondary)
                    if docker.unhealthyCount > 0 {
                        statBadge("异常 \(docker.unhealthyCount)", color: .red)
                    }
                    Spacer()
                    Toggle("仅运行中", isOn: $onlyRunning)
                        .toggleStyle(.checkbox)
                        .font(.system(size: 10))
                }

                if filteredContainers.isEmpty {
                    Text("无匹配的容器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 12)
                } else {
                    ForEach(filteredContainers) { container in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(containerColor(container))
                                    .frame(width: 7, height: 7)
                                Text(container.name)
                                    .font(.system(size: 12, weight: .semibold))
                                    .lineLimit(1)
                                Spacer()
                                if let health = container.health {
                                    Text(health)
                                        .font(.system(size: 9, weight: .medium))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            (health == "healthy" ? Color.green : Color.red).opacity(0.15),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(health == "healthy" ? .green : .red)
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
                                        Text(String(format: "CPU %.1f%%", cpu))
                                    }
                                    if let mem = container.memoryUsedBytes {
                                        if let lim = container.memoryLimitBytes, lim > 0 {
                                            Text("RAM \(MetricFormatting.bytes(mem)) / \(MetricFormatting.bytes(lim))")
                                        } else {
                                            Text("RAM \(MetricFormatting.bytes(mem))")
                                        }
                                    }
                                    Spacer()
                                }
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(.primary.opacity(0.85))
                            }
                        }
                        .padding(9)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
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

    private func statBadge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }
}
