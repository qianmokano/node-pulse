import NodePulseCore
import SwiftUI

struct GPUThermalTabView: View {
    let snapshot: TelemetrySnapshot
    let history: [HistoryPoint]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if snapshot.gpu.available && !snapshot.gpu.devices.isEmpty {
                ForEach(snapshot.gpu.devices) { device in
                    PulseSectionCard(
                        title: device.name,
                        trailing: snapshot.gpu.vendor?.uppercased()
                    ) {
                        if let util = device.utilizationPercent {
                            MetricBarView(label: String(localized: "GPU 利用率"), percent: util, detail: String(format: "%.1f%%", util))
                        }

                        if let used = device.memoryUsedBytes, let total = device.memoryTotalBytes, total > 0 {
                            let pct = (Double(used) / Double(total)) * 100.0
                            MetricBarView(
                                label: String(localized: "显存占用"),
                                percent: pct,
                                detail: "\(MetricFormatting.bytes(used)) / \(MetricFormatting.bytes(total))"
                            )
                        }

                        HStack(spacing: 14) {
                            if let temp = device.temperatureC {
                                Label(String(format: "%.1f°C", temp), systemImage: "thermometer.medium")
                                    .foregroundStyle(PulseMetrics.temperatureColor(for: temp) ?? .secondary)
                            }
                            if let power = device.powerWatts {
                                if let limit = device.powerLimitWatts {
                                    Label(String(format: "%.1fW / %.0fW", power, limit), systemImage: "bolt.fill")
                                } else {
                                    Label(String(format: "%.1fW", power), systemImage: "bolt.fill")
                                }
                            }
                            Spacer()
                        }
                        .font(.pulse(.caption, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                }
            } else {
                ContentUnavailableView(
                    "未检测到受支持的 GPU",
                    systemImage: "cpu",
                    description: Text("支持 Apple Silicon（免 sudo IOKit/IOReport）与 Linux NVIDIA 显卡")
                )
                .padding(.vertical, 8)
                .pulseCardSurface(cornerMinimum: 14)
            }

            if hasPowerMetrics {
                PulseSectionCard(title: String(localized: "实时功耗")) {
                    HStack(spacing: 8) {
                        if let system = snapshot.thermal.systemPowerWatts {
                            powerTile(String(localized: "整机"), system)
                        }
                        if let soc = snapshot.thermal.socPowerWatts {
                            powerTile("SoC", soc)
                        }
                        if let cpu = snapshot.thermal.cpuPowerWatts {
                            powerTile("CPU", cpu)
                        }
                        if let gpu = snapshot.thermal.gpuPowerWatts {
                            powerTile("GPU", gpu)
                        }
                        if let ane = snapshot.thermal.anePowerWatts {
                            powerTile("ANE", ane)
                        }
                    }
                }
            }

            PulseSectionCard(
                title: String(localized: "温度传感器"),
                trailing: snapshot.thermal.cpuTempC.map { String(format: "CPU %.1f°C", $0) }
            ) {
                if snapshot.thermal.sensors.isEmpty {
                    Text("无可用温度传感器读数")
                        .font(.pulse(.caption))
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 6) {
                        ForEach(Array(snapshot.thermal.sensors.enumerated()), id: \.offset) { _, sensor in
                            HStack {
                                Text(sensor.name)
                                    .font(.pulse(.caption))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer()
                                Text(String(format: "%.1f°C", sensor.tempC))
                                    .font(.pulse(.caption, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .contentTransition(.numericText())
                                    .foregroundStyle(PulseMetrics.temperatureColor(for: sensor.tempC) ?? .primary)
                            }
                        }
                    }
                }
            }
        }
    }

    private var hasPowerMetrics: Bool {
        snapshot.thermal.systemPowerWatts != nil
            || snapshot.thermal.socPowerWatts != nil
            || snapshot.thermal.cpuPowerWatts != nil
            || snapshot.thermal.gpuPowerWatts != nil
            || snapshot.thermal.anePowerWatts != nil
    }

    private func powerTile(_ title: String, _ watts: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.pulse(.caption, weight: .medium))
                .foregroundStyle(.secondary)
            Text(String(format: "%.1fW", watts))
                .font(.pulse(.title, weight: .bold, design: .rounded))
                .monospacedDigit()
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05), in: ConcentricRectangle(corners: .concentric(minimum: .fixed(10)), isUniform: true))
    }
}
