import NodePulseCore
import SwiftUI

struct GPUThermalTabView: View {
    let snapshot: TelemetrySnapshot
    let history: [HistoryPoint]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if snapshot.gpu.available && !snapshot.gpu.devices.isEmpty {
                ForEach(snapshot.gpu.devices) { device in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(device.name)
                                .font(.system(size: 12, weight: .semibold))
                            Spacer()
                            if let vendor = snapshot.gpu.vendor {
                                Text(vendor.uppercased())
                                    .font(.system(size: 9, weight: .semibold))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                            }
                        }

                        if let util = device.utilizationPercent {
                            MetricBarView(label: "GPU 利用率", percent: util, detail: String(format: "%.1f%%", util))
                        }

                        if let used = device.memoryUsedBytes, let total = device.memoryTotalBytes, total > 0 {
                            let pct = (Double(used) / Double(total)) * 100.0
                            MetricBarView(
                                label: "显存占用",
                                percent: pct,
                                detail: "\(MetricFormatting.bytes(used)) / \(MetricFormatting.bytes(total))"
                            )
                        }

                        HStack(spacing: 14) {
                            if let temp = device.temperatureC {
                                Label(String(format: "%.1f°C", temp), systemImage: "thermometer.medium")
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
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    }
                    .padding(10)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                }
            } else {
                emptyBox("该主机未检测到受支持的 GPU（支持 Apple Silicon 与 Linux NVIDIA）")
            }

            // Power breakdown (Apple Silicon / NVIDIA)
            if hasPowerMetrics {
                VStack(alignment: .leading, spacing: 8) {
                    Text("实时功耗分布")
                        .font(.system(size: 11, weight: .semibold))
                    HStack(spacing: 10) {
                        if let soc = snapshot.thermal.socPowerWatts {
                            powerTile("SoC 总功耗", soc, .orange)
                        }
                        if let cpu = snapshot.thermal.cpuPowerWatts {
                            powerTile("CPU", cpu, .blue)
                        }
                        if let gpu = snapshot.thermal.gpuPowerWatts {
                            powerTile("GPU", gpu, .green)
                        }
                        if let ane = snapshot.thermal.anePowerWatts {
                            powerTile("ANE", ane, .purple)
                        }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
            }

            // Thermal sensors
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("温度传感器")
                        .font(.system(size: 11, weight: .semibold))
                    Spacer()
                    if let cpuTemp = snapshot.thermal.cpuTempC {
                        Text(String(format: "CPU %.1f°C", cpuTemp))
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(cpuTemp >= 85 ? .red : (cpuTemp >= 70 ? .orange : .green))
                    }
                }

                if snapshot.thermal.sensors.isEmpty {
                    Text("无可用温度传感器读数")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(snapshot.thermal.sensors) { sensor in
                        HStack {
                            Text(sensor.name)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Spacer()
                            Text(String(format: "%.1f°C", sensor.tempC))
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(sensor.tempC >= 85 ? .red : (sensor.tempC >= 70 ? .orange : .primary))
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
        }
    }

    private var hasPowerMetrics: Bool {
        snapshot.thermal.socPowerWatts != nil
            || snapshot.thermal.cpuPowerWatts != nil
            || snapshot.thermal.gpuPowerWatts != nil
            || snapshot.thermal.anePowerWatts != nil
    }

    private func powerTile(_ title: String, _ watts: Double, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
            Text(String(format: "%.1fW", watts))
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }

    private func emptyBox(_ message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
    }
}
