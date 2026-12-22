import NodePulseCore
import SwiftUI

struct OverviewTabView: View {
    let snapshot: TelemetrySnapshot
    let history: [HistoryPoint]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionCard(title: "CPU · \(String(format: "%.1f%%", snapshot.cpu.usagePercent))") {
                SparklineView(points: history, valueKeyPath: \.cpuPercent, tint: .blue, height: 48)
                HStack {
                    Text(snapshot.host.cpuModel)
                        .lineLimit(1)
                    Spacer()
                    Text("\(snapshot.host.cpuCoresLogical) 核 · Load \(String(format: "%.2f / %.2f / %.2f", snapshot.cpu.load1, snapshot.cpu.load5, snapshot.cpu.load15))")
                        .monospacedDigit()
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }

            sectionCard(title: "内存 · \(MetricFormatting.bytes(snapshot.memory.usedBytes)) / \(MetricFormatting.bytes(snapshot.memory.totalBytes))") {
                MetricBarView(
                    label: "压力：\(snapshot.memory.pressure)",
                    percent: snapshot.memory.usedPercent,
                    detail: String(format: "%.1f%%", snapshot.memory.usedPercent)
                )
                SparklineView(points: history, valueKeyPath: \.memoryPercent, tint: .purple, height: 34)
                HStack {
                    Text("可用：\(MetricFormatting.bytes(snapshot.memory.availableBytes))")
                    Spacer()
                    if snapshot.memory.swapTotalBytes > 0 {
                        Text("Swap：\(MetricFormatting.bytes(snapshot.memory.swapUsedBytes)) / \(MetricFormatting.bytes(snapshot.memory.swapTotalBytes))")
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            }

            sectionCard(title: "网络 · \(snapshot.network.primaryInterface.isEmpty ? "All" : snapshot.network.primaryInterface)") {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("下行速率")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text("↓ \(MetricFormatting.rate(snapshot.network.rxBytesPerSec))")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                        Text("累计 \(MetricFormatting.bytes(snapshot.network.rxTotalBytes))")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                    Divider().frame(height: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("上行速率")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                        Text("↑ \(MetricFormatting.rate(snapshot.network.txBytesPerSec))")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                        Text("累计 \(MetricFormatting.bytes(snapshot.network.txTotalBytes))")
                            .font(.system(size: 9))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                }
            }

            sectionCard(title: "磁盘挂载（\(snapshot.disks.count)）") {
                if snapshot.disks.isEmpty {
                    Text("未检测到物理磁盘挂载")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        ForEach(snapshot.disks) { disk in
                            MetricBarView(
                                label: "\(disk.mountPoint) (\(disk.fsType))",
                                percent: disk.usedPercent,
                                detail: "\(MetricFormatting.bytes(disk.usedBytes)) / \(MetricFormatting.bytes(disk.totalBytes))"
                            )
                        }
                    }
                }
            }

            sectionCard(title: "系统信息") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    infoRow("主机名", snapshot.host.hostname)
                    infoRow("系统", "\(snapshot.host.platform) (\(snapshot.host.arch))")
                    infoRow("内核", snapshot.host.kernel)
                    infoRow("运行时间", MetricFormatting.uptime(snapshot.host.uptimeSeconds))
                    infoRow("Agent 版本", "v\(snapshot.host.agentVersion)")
                }
            }
        }
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 10, weight: .medium))
                .lineLimit(1)
        }
    }

    private func sectionCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
            content()
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
