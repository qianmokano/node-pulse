import NodePulseCore
import SwiftUI

struct DockerTabView: View {
    enum FilterMode: CaseIterable, Identifiable {
        case all
        case running
        var id: Self { self }

        var title: String {
            switch self {
            case .all: return String(localized: "全部")
            case .running: return String(localized: "运行中")
            }
        }
    }

    let docker: DockerMetrics
    /// The daemon no longer answers, so `docker` holds the last known values, if any.
    let isStale: Bool
    @State private var filterMode: FilterMode = .all

    private var filteredContainers: [DockerContainer] {
        filterMode == .running ? docker.containers.filter { $0.state == "running" } : docker.containers
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if isStale, docker.available {
                Label("Docker 没有响应，以下是最后一次读数", systemImage: "clock.arrow.circlepath")
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
            }
            if !docker.available {
                ContentUnavailableView {
                    Label(isStale ? "Docker 没有响应" : "未检测到 Docker Daemon", systemImage: "shippingbox")
                } description: {
                    Text(isStale ? String(localized: "容器状态暂时未知") : docker.socket.map { "Socket: \($0)" } ?? String(localized: "兼容 Linux Docker、Colima、OrbStack 与 Docker Desktop"))
                }
                .padding(.vertical, 24)
                .pulseCardSurface(cornerMinimum: 14)
            } else {
                HStack(spacing: 6) {
                    PulseTagPill(text: String(localized: "运行 \(docker.runningCount)"), tint: .secondary)
                    PulseTagPill(text: String(localized: "停止 \(docker.inactiveCount)"), tint: .secondary)
                    if docker.pausedCount > 0 {
                        PulseTagPill(text: String(localized: "暂停 \(docker.pausedCount)"), tint: .secondary)
                    }
                    if docker.restartingCount > 0 {
                        PulseTagPill(text: String(localized: "重启中 \(docker.restartingCount)"), tint: .orange)
                    }
                    if docker.unhealthyCount > 0 {
                        PulseTagPill(text: String(localized: "异常 \(docker.unhealthyCount)"), tint: .red)
                    }
                    Spacer()
                    GlassSegmentedControl(
                        options: FilterMode.allCases,
                        selection: $filterMode,
                        label: \.title,
                        compact: true
                    )
                }

                if filteredContainers.isEmpty {
                    ContentUnavailableView("无匹配容器", systemImage: "tray")
                        .padding(.vertical, 16)
                } else {
                    PulseListCard(items: filteredContainers, row: containerRow)
                }
            }
        }
    }

    private func containerRow(_ container: DockerContainer) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(containerColor(container))
                .frame(width: 7.5, height: 7.5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(container.name)
                        .font(.pulse(.body, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                    if let health = container.health, health != "healthy" {
                        PulseTagPill(text: health, tint: health == "unhealthy" ? .red : .secondary)
                    }
                }
                Text("\(container.image) · \(container.statusText)")
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if container.state == "running" {
                VStack(alignment: .trailing, spacing: 2) {
                    if let cpu = container.cpuPercent {
                        Text(String(format: "%.1f%%", cpu))
                            .font(.pulse(.body, weight: .bold, design: .rounded))
                    }
                    if let memory = container.memoryUsedBytes {
                        Text(MetricFormatting.bytes(memory))
                            .font(.pulse(.caption, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .monospacedDigit()
                .contentTransition(.numericText())
                .fixedSize()
            }
        }
        .help(containerHelp(container))
    }

    private func containerHelp(_ container: DockerContainer) -> String {
        var lines = [container.name, container.image, container.statusText]
        if let used = container.memoryUsedBytes, let limit = container.memoryLimitBytes, limit > 0 {
            lines.append(String(localized: "内存 \(MetricFormatting.bytes(used)) / \(MetricFormatting.bytes(limit))"))
        }
        return lines.joined(separator: "\n")
    }

    private func containerColor(_ c: DockerContainer) -> Color {
        if c.health == "unhealthy" { return .red }
        if c.state == "running" { return .green }
        if c.state == "restarting" { return .orange }
        return .secondary
    }
}
