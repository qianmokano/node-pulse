import NodePulseCore
import SwiftUI

struct OverviewTabView: View {
    let snapshot: TelemetrySnapshot
    let history: [HistoryPoint]
    @Environment(\.alertThresholds) private var thresholds
    @Environment(\.isStaleData) private var isStale

    private var areDisksStale: Bool { snapshot.disksStale == true }

    private var fullestDisk: DiskMetrics? {
        snapshot.disks.max { $0.usedPercent < $1.usedPercent }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Hero circular capacity gauges
            HStack(spacing: 9) {
                MetricRingGauge(
                    title: "CPU",
                    percent: snapshot.cpu.usagePercent,
                    subtitle: String(localized: "\(snapshot.host.cpuCoresLogical) 核"),
                    alertAt: thresholds.cpu
                )
                MetricRingGauge(
                    title: String(localized: "内存"),
                    percent: snapshot.memory.usedPercent,
                    subtitle: MetricFormatting.bytes(snapshot.memory.usedBytes)
                )
                MetricRingGauge(
                    title: String(localized: "磁盘"),
                    percent: areDisksStale ? nil : snapshot.maxDiskPercent,
                    subtitle: areDisksStale ? String(localized: "无响应") : (fullestDisk?.mountPoint ?? "—"),
                    alertAt: thresholds.disk
                )
                if let gpuPct = snapshot.primaryGpuPercent {
                    MetricRingGauge(
                        title: "GPU",
                        percent: gpuPct,
                        subtitle: snapshot.thermal.gpuPowerWatts.map { String(format: "%.1fW", $0) } ?? (snapshot.gpu.vendor?.uppercased() ?? "GPU")
                    )
                }
            }

            PulseSectionCard(
                title: String(localized: "CPU 负载趋势"),
                trailing: String(format: "%.1f%% · Load %.2f / %.2f / %.2f", snapshot.cpu.usagePercent, snapshot.cpu.load1, snapshot.cpu.load5, snapshot.cpu.load15)
            ) {
                SparklineView(points: history, valueKeyPath: \.cpuPercent, tint: PulseMetrics.thresholdColor(for: snapshot.cpu.usagePercent, alertAt: thresholds.cpu), height: 50)

                if !snapshot.cpu.perCorePercent.isEmpty {
                    perCoreHeatmap(cores: snapshot.cpu.perCorePercent)
                }

                Text(snapshot.host.cpuModel)
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            PulseSectionCard(
                title: String(localized: "内存构成"),
                trailing: "\(MetricFormatting.bytes(snapshot.memory.usedBytes)) / \(MetricFormatting.bytes(snapshot.memory.totalBytes))"
            ) {
                MetricBarView(
                    label: String(localized: "压力：\(snapshot.memory.pressure)"),
                    percent: snapshot.memory.usedPercent,
                    detail: String(format: "%.1f%%", snapshot.memory.usedPercent)
                )
                SparklineView(points: history, valueKeyPath: \.memoryPercent, tint: PulseMetrics.thresholdColor(for: snapshot.memory.usedPercent), height: 34)
                HStack {
                    Text("可用 \(MetricFormatting.bytes(snapshot.memory.availableBytes))")
                    Spacer()
                    if snapshot.memory.swapTotalBytes > 0 {
                        Text("Swap \(MetricFormatting.bytes(snapshot.memory.swapUsedBytes)) / \(MetricFormatting.bytes(snapshot.memory.swapTotalBytes))")
                    }
                }
                .font(.pulse(.caption))
                .foregroundStyle(.secondary)
            }

            PulseSectionCard(
                title: String(localized: "网络吞吐"),
                trailing: snapshot.network.primaryInterface.isEmpty ? "All" : snapshot.network.primaryInterface
            ) {
                HStack(spacing: 14) {
                    networkTile(
                        icon: "arrow.down.circle.fill",
                        label: String(localized: "下行"),
                        rate: MetricFormatting.rate(snapshot.network.rxBytesPerSec),
                        total: MetricFormatting.bytes(snapshot.network.rxTotalBytes)
                    )
                    networkTile(
                        icon: "arrow.up.circle.fill",
                        label: String(localized: "上行"),
                        rate: MetricFormatting.rate(snapshot.network.txBytesPerSec),
                        total: MetricFormatting.bytes(snapshot.network.txTotalBytes)
                    )
                }
            }

            PulseSectionCard(title: String(localized: "磁盘挂载"), trailing: String(localized: "\(snapshot.disks.count) 卷")) {
                if areDisksStale {
                    Text(snapshot.disks.isEmpty ? "磁盘没有响应，暂时无法读取" : "磁盘没有响应，以下是最后一次读数")
                        .font(.pulse(.caption))
                        .foregroundStyle(.secondary)
                }
                if snapshot.disks.isEmpty, !areDisksStale {
                    Text("未检测到物理磁盘挂载")
                        .font(.pulse(.caption))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 8) {
                        ForEach(snapshot.disks) { disk in
                            MetricBarView(
                                label: "\(disk.mountPoint) (\(disk.fsType))",
                                percent: disk.usedPercent,
                                detail: "\(MetricFormatting.bytes(disk.usedBytes)) / \(MetricFormatting.bytes(disk.totalBytes))",
                                alertAt: thresholds.disk
                            )
                        }
                    }
                    .environment(\.isStaleData, isStale || areDisksStale)
                }
            }

            PulseSectionCard(title: String(localized: "主机信息"), trailing: "Agent v\(snapshot.host.agentVersion)") {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    infoRow(String(localized: "主机名"), snapshot.host.hostname)
                    infoRow(String(localized: "系统"), "\(snapshot.host.platform) (\(snapshot.host.arch))")
                    infoRow(String(localized: "内核"), snapshot.host.kernel)
                    infoRow(String(localized: "持续运行"), MetricFormatting.uptime(snapshot.host.uptimeSeconds))
                }
            }
        }
    }

    /// Never a warning color: one busy core is normal.
    private func perCoreHeatmap(cores: [Double]) -> some View {
        let shown = Array(cores.prefix(32).enumerated())
        return HStack(spacing: 3) {
            ForEach(shown, id: \.offset) { idx, pct in
                let clamped = min(max(pct, 0), 100)
                GeometryReader { geo in
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(isStale ? PulseMetrics.stale : PulseMetrics.normal)
                            .frame(height: max(3, geo.size.height * clamped / 100))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 2, style: .continuous))
                }
                .frame(height: 18)
                .help("Core \(idx): \(String(format: "%.1f%%", clamped))")
            }
        }
    }

    private func networkTile(icon: String, label: String, rate: String, total: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(isStale ? PulseMetrics.stale : PulseMetrics.normal)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.pulse(.caption, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(rate)
                    .font(.pulse(.body, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                Text("累计 \(total)")
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: ConcentricRectangle(corners: .concentric(minimum: .fixed(10)), isUniform: true))
    }

    private func infoRow(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key)
                .font(.pulse(.caption))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.pulse(.caption, weight: .medium))
                .lineLimit(1)
        }
    }
}
