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

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            topRow
            if let summary = state.effectiveSummary {
                metricsGrid(summary: summary)
                bottomMetadataRow(summary: summary)
            } else {
                statusPlaceholderRow
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(borderColor, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onSelect)
        .contextMenu {
            Button("在 \(terminalName) 中打开 SSH", action: onSSH)
            Button("复制地址（\(node.connection.copyableAddress)）", action: onCopyIP)
            Button(node.isPinnedInMenuBar ? "取消状态栏置顶" : "置顶到状态栏摘要", action: onTogglePin)
        }
    }

    private var topRow: some View {
        HStack(spacing: 6) {
            StatusDotView(
                isOnline: state.status.isOnline,
                isConnecting: state.status == .connecting
            )

            Text(node.name)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)

            if node.isPinnedInMenuBar {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
            }

            badge(node.connection.badgeLabel, color: .accentColor)

            if let os = state.effectiveSummary?.os {
                badge(os == "macos" ? "macOS" : os.capitalized, color: .secondary)
            }

            Spacer()

            if let rtt = state.rttMs, state.status.isOnline {
                Text("\(rtt)ms")
                    .font(.system(size: 10))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            Button(action: onSSH) {
                HStack(spacing: 3) {
                    Image(systemName: "terminal")
                    Text("SSH")
                }
                .font(.system(size: 10, weight: .medium))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.plain)
            .help("在 \(terminalName) 中打开 SSH")
        }
    }

    private func metricsGrid(summary: SummaryResponse) -> some View {
        HStack(spacing: 10) {
            VStack(spacing: 6) {
                HStack(spacing: 8) {
                    MetricBarView(label: "CPU", percent: summary.cpuPercent)
                    MetricBarView(label: "RAM", percent: summary.memoryPercent)
                }
                HStack(spacing: 8) {
                    if let gpu = summary.gpuPercent {
                        MetricBarView(label: "GPU", percent: gpu)
                    } else {
                        MetricBarView(label: "Load", percent: min(summary.load1 * 20, 100), detail: String(format: "%.2f", summary.load1))
                    }
                    MetricBarView(label: "DSK", percent: summary.maxDiskPercent)
                }
            }

            SparklineView(points: state.history, valueKeyPath: \.cpuPercent, tint: .accentColor, height: 34)
                .frame(width: 68)
        }
    }

    private func bottomMetadataRow(summary: SummaryResponse) -> some View {
        HStack(spacing: 8) {
            if let temp = summary.cpuTempC {
                Label(String(format: "%.0f°C", temp), systemImage: "thermometer.medium")
            }
            if let power = summary.socPowerWatts {
                Label(String(format: "%.1fW", power), systemImage: "bolt.fill")
            }
            if summary.dockerTotal > 0 {
                Label("\(summary.dockerRunning)/\(summary.dockerTotal)", systemImage: "shippingbox")
                    .foregroundStyle(summary.dockerUnhealthy > 0 ? .red : .secondary)
            }
            Spacer()
            Text("↓\(MetricFormatting.rate(summary.rxBytesPerSec)) ↑\(MetricFormatting.rate(summary.txBytesPerSec))")
                .monospacedDigit()
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }

    private var statusPlaceholderRow: some View {
        HStack {
            switch state.status {
            case .idle, .connecting:
                ProgressView()
                    .controlSize(.small)
                Text("正在连接 \(node.connection.displayAddress)…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .offline(let reason):
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.red)
                Text("离线：\(reason)")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            case .online:
                Text("已连接，等待快照…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 6)
    }

    private var borderColor: Color {
        if case .offline = state.status {
            return Color.red.opacity(0.35)
        }
        return Color.primary.opacity(0.08)
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
            .foregroundStyle(color)
    }
}
