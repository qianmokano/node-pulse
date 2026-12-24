import NodePulseCore
import SwiftUI

struct NodeCardView: View {
    let node: NodeConfig
    let state: NodeRuntimeState
    let terminalName: String
    let onSelect: () -> Void
    let onSSH: () -> Void
    let onCopyIP: () -> Void
    let onTogglePin: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.alertThresholds) private var thresholds
    @State private var isHovered = false

    private var isOffline: Bool { state.offlineReason != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            topRow
            if let summary = state.effectiveSummary {
                metricsGrid(summary: summary)
                    .staleData(isOffline)
                if let reason = state.offlineReason {
                    offlineRow(reason: reason)
                } else {
                    bottomMetadataRow(summary: summary)
                }
            } else {
                statusPlaceholderRow
            }
        }
        .padding(12)
        .pulseCardSurface(isHovered: isHovered, isOffline: isOffline, cornerMinimum: 16)
        .contentShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(16)), isUniform: true))
        .onHover { hovering in
            isHovered = hovering
        }
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button("在 \(terminalName) 中打开 SSH", systemImage: "terminal", action: onSSH)
            Button("复制地址（\(node.connection.copyableAddress)）", systemImage: "doc.on.doc", action: onCopyIP)
            Divider()
            Button("编辑节点 / 配置 Token…", systemImage: "pencil", action: onEdit)
            Button(
                node.isPinnedInMenuBar ? "取消状态栏置顶" : "置顶到状态栏摘要",
                systemImage: node.isPinnedInMenuBar ? "pin.slash" : "pin",
                action: onTogglePin
            )
            Divider()
            Button("删除节点…", systemImage: "trash", role: .destructive, action: onDelete)
        }
    }

    private var topRow: some View {
        HStack(spacing: 6) {
            StatusDotView(
                isOnline: state.status.isOnline,
                isConnecting: state.status == .connecting
            )

            Text(node.name)
                .font(.pulse(.title, weight: .semibold, design: .rounded))
                .lineLimit(1)

            if node.isPinnedInMenuBar {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }

            PulseTagPill(text: node.connection.badgeLabel, tint: .secondary)

            if let os = state.effectiveSummary?.os {
                PulseTagPill(text: os == "macos" ? "macOS" : os.capitalized, tint: .secondary)
            }

            Spacer(minLength: 4)

            if let rtt = state.rttMs, state.status.isOnline {
                Text("\(rtt)ms")
                    .font(.pulse(.caption, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .foregroundStyle(.secondary)
            }

            Button(action: onSSH) {
                Label("SSH", systemImage: "terminal")
                    .font(.pulse(.caption, weight: .semibold))
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.capsule)
            .controlSize(.mini)
            .help("在 \(terminalName) 中打开 SSH")

            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)
                .opacity(isHovered ? 1 : 0.55)
        }
    }

    private func metricsGrid(summary: SummaryResponse) -> some View {
        HStack(spacing: 12) {
            VStack(spacing: 7) {
                HStack(spacing: 10) {
                    MetricBarView(label: "CPU", percent: summary.cpuPercent, alertAt: thresholds.cpu)
                    MetricBarView(label: String(localized: "内存"), percent: summary.memoryPercent)
                }
                HStack(spacing: 10) {
                    if let gpu = summary.gpuPercent {
                        MetricBarView(label: "GPU", percent: gpu)
                    } else {
                        MetricBarView(
                            label: String(localized: "负载"),
                            percent: state.loadPercent,
                            detail: String(format: "%.2f", summary.load1)
                        )
                    }
                    if summary.disksStale == true {
                        MetricBarView(label: String(localized: "磁盘"), percent: nil, detail: String(localized: "无响应"))
                            .help("Agent 暂时无法读取磁盘，用量未知")
                    } else {
                        MetricBarView(label: String(localized: "磁盘"), percent: summary.maxDiskPercent, alertAt: thresholds.disk)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("CPU 趋势")
                    .font(.pulse(.caption, weight: .semibold))
                    .foregroundStyle(.secondary)
                SparklineView(
                    points: state.history,
                    valueKeyPath: \.cpuPercent,
                    tint: PulseMetrics.thresholdColor(for: summary.cpuPercent, alertAt: thresholds.cpu),
                    height: 34,
                    fitsToPeak: true
                )
            }
            .frame(width: 72)
            .help("近期 CPU 占用，纵轴按峰值缩放")
        }
    }

    private func offlineRow(reason: OfflineReason) -> some View {
        HStack(spacing: 6) {
            OfflineNoticeView(reason: reason, lastUpdated: state.lastUpdated)
            Spacer(minLength: 4)
            if reason.kind != .other {
                Button(reason.kind == .token ? "配置 Token" : "修改地址", action: onEdit)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.mini)
            }
        }
    }

    private func bottomMetadataRow(summary: SummaryResponse) -> some View {
        HStack(spacing: 9) {
            if let temp = summary.cpuTempC {
                Label(String(format: "%.0f°C", temp), systemImage: "thermometer.medium")
                    .foregroundStyle(PulseMetrics.temperatureColor(for: temp) ?? .secondary)
            }
            if let power = summary.systemPowerWatts ?? summary.socPowerWatts {
                Label(String(format: "%.1fW", power), systemImage: "bolt.fill")
            }
            if summary.dockerStale == true {
                Label("无响应", systemImage: "shippingbox")
                    .help("Docker 没有响应，容器状态未知")
            } else if summary.dockerTotal > 0 {
                Label("\(summary.dockerRunning)/\(summary.dockerTotal)", systemImage: "shippingbox")
                    .foregroundStyle(summary.dockerUnhealthy > 0 ? .red : .secondary)
                    .help(dockerHelp(summary))
            }
            Spacer()
            Text("↓\(MetricFormatting.rate(summary.rxBytesPerSec))  ↑\(MetricFormatting.rate(summary.txBytesPerSec))")
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .font(.pulse(.body, weight: .medium))
        .lineLimit(1)
        .foregroundStyle(.secondary)
    }

    private func dockerHelp(_ summary: SummaryResponse) -> String {
        let base = String(localized: "Docker：\(summary.dockerTotal) 个容器，\(summary.dockerRunning) 个运行中")
        return summary.dockerUnhealthy > 0 ? String(localized: "\(base)，\(summary.dockerUnhealthy) 个异常") : base
    }

    private var statusPlaceholderRow: some View {
        HStack(spacing: 8) {
            switch state.status {
            case .idle, .connecting:
                Image(systemName: "dot.radiowaves.left.and.right")
                    .foregroundStyle(.orange)
                    .symbolEffect(.pulse.byLayer, options: .repeating)
                VStack(alignment: .leading, spacing: 1) {
                    Text("正在连接…")
                        .font(.pulse(.body, weight: .medium))
                    Text(node.connection.displayAddress)
                        .font(.pulse(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            case .offline(let reason):
                HStack(spacing: 6) {
                    Image(systemName: reason.kind == .token ? "key.slash.fill" : "wifi.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(Color.red.opacity(0.85), in: Circle())
                    VStack(alignment: .leading, spacing: 1) {
                        Text(reason.message)
                            .font(.pulse(.body, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text(node.connection.displayAddress)
                            .font(.pulse(.caption))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                Button(reason.kind == .token ? "配置 Token" : "编辑") {
                    onEdit()
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.mini)
            case .online:
                ProgressView()
                    .controlSize(.small)
                Text("已连接，等待快照…")
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(.vertical, 4)
    }
}
