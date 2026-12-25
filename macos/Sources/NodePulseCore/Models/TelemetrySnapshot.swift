import Foundation

/// The protocol version this app understands.
public let supportedSchemaVersion = 1

public struct HealthResponse: Codable, Sendable, Equatable {
    public let status: String
    public let schemaVersion: Int
    public let agentVersion: String

    public init(status: String, schemaVersion: Int, agentVersion: String) {
        self.status = status
        self.schemaVersion = schemaVersion
        self.agentVersion = agentVersion
    }
}

public struct TelemetrySnapshot: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let timestamp: String
    public let host: HostInfo
    public let cpu: CpuMetrics
    public let memory: MemoryMetrics
    public let disks: [DiskMetrics]
    /// The agent could not read the disks for a while, so `disks` holds the last known values, if any.
    /// Nil for agents that do not report this.
    public let disksStale: Bool?
    public let network: NetworkMetrics
    public let gpu: GpuMetrics
    public let thermal: ThermalMetrics
    public let docker: DockerMetrics
    /// The same as `disksStale`, for a Docker daemon that no longer answers.
    public let dockerStale: Bool?
    public let topProcesses: [ProcessMetrics]

    public var maxDiskPercent: Double {
        disks.map(\.usedPercent).max() ?? 0
    }

    public var primaryGpuPercent: Double? {
        gpu.devices.compactMap(\.utilizationPercent).max()
    }

    public func toSummary() -> SummaryResponse {
        SummaryResponse(
            schemaVersion: schemaVersion,
            timestamp: timestamp,
            hostname: host.hostname,
            os: host.os,
            arch: host.arch,
            cpuPercent: cpu.usagePercent,
            memoryPercent: memory.usedPercent,
            gpuPercent: primaryGpuPercent,
            maxDiskPercent: maxDiskPercent,
            disksStale: disksStale,
            load1: cpu.load1,
            rxBytesPerSec: network.rxBytesPerSec,
            txBytesPerSec: network.txBytesPerSec,
            cpuTempC: thermal.cpuTempC,
            systemPowerWatts: thermal.systemPowerWatts,
            socPowerWatts: thermal.socPowerWatts,
            dockerRunning: docker.runningCount,
            dockerTotal: docker.runningCount + docker.stoppedCount,
            dockerUnhealthy: docker.unhealthyCount,
            dockerStale: dockerStale,
            uptimeSeconds: host.uptimeSeconds
        )
    }

    public func toHistoryPoint() -> HistoryPoint {
        HistoryPoint(
            timestamp: timestamp,
            cpuPercent: cpu.usagePercent,
            memoryPercent: memory.usedPercent,
            gpuPercent: primaryGpuPercent,
            rxBytesPerSec: network.rxBytesPerSec,
            txBytesPerSec: network.txBytesPerSec
        )
    }
}

public struct SummaryResponse: Codable, Sendable, Equatable {
    public let schemaVersion: Int
    public let timestamp: String
    public let hostname: String
    public let os: String
    public let arch: String
    public let cpuPercent: Double
    public let memoryPercent: Double
    public let gpuPercent: Double?
    public let maxDiskPercent: Double
    /// `maxDiskPercent` is the last known value, or 0 if there never was one.
    public let disksStale: Bool?
    public let load1: Double
    public let rxBytesPerSec: UInt64
    public let txBytesPerSec: UInt64
    public let cpuTempC: Double?
    /// Whole-machine power draw; nil for agents older than 0.1.2 and unsupported hosts.
    public let systemPowerWatts: Double?
    public let socPowerWatts: Double?
    public let dockerRunning: Int
    public let dockerTotal: Int
    public let dockerUnhealthy: Int
    /// The Docker counts are the last known ones.
    public let dockerStale: Bool?
    public let uptimeSeconds: UInt64

    public init(
        schemaVersion: Int,
        timestamp: String,
        hostname: String,
        os: String,
        arch: String,
        cpuPercent: Double,
        memoryPercent: Double,
        gpuPercent: Double?,
        maxDiskPercent: Double,
        disksStale: Bool? = nil,
        load1: Double,
        rxBytesPerSec: UInt64,
        txBytesPerSec: UInt64,
        cpuTempC: Double?,
        systemPowerWatts: Double? = nil,
        socPowerWatts: Double?,
        dockerRunning: Int,
        dockerTotal: Int,
        dockerUnhealthy: Int,
        dockerStale: Bool? = nil,
        uptimeSeconds: UInt64
    ) {
        self.schemaVersion = schemaVersion
        self.timestamp = timestamp
        self.hostname = hostname
        self.os = os
        self.arch = arch
        self.cpuPercent = cpuPercent
        self.memoryPercent = memoryPercent
        self.gpuPercent = gpuPercent
        self.maxDiskPercent = maxDiskPercent
        self.disksStale = disksStale
        self.load1 = load1
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
        self.cpuTempC = cpuTempC
        self.systemPowerWatts = systemPowerWatts
        self.socPowerWatts = socPowerWatts
        self.dockerRunning = dockerRunning
        self.dockerTotal = dockerTotal
        self.dockerUnhealthy = dockerUnhealthy
        self.dockerStale = dockerStale
        self.uptimeSeconds = uptimeSeconds
    }
}

public struct HistoryPoint: Codable, Sendable, Equatable, Identifiable {
    public var id: String { timestamp }
    public let timestamp: String
    public let cpuPercent: Double
    public let memoryPercent: Double
    public let gpuPercent: Double?
    public let rxBytesPerSec: UInt64
    public let txBytesPerSec: UInt64

    public init(
        timestamp: String,
        cpuPercent: Double,
        memoryPercent: Double,
        gpuPercent: Double?,
        rxBytesPerSec: UInt64,
        txBytesPerSec: UInt64
    ) {
        self.timestamp = timestamp
        self.cpuPercent = cpuPercent
        self.memoryPercent = memoryPercent
        self.gpuPercent = gpuPercent
        self.rxBytesPerSec = rxBytesPerSec
        self.txBytesPerSec = txBytesPerSec
    }
}

public struct BootstrapEvent: Codable, Sendable, Equatable {
    public let snapshot: TelemetrySnapshot
    public let history: [HistoryPoint]
}

public struct HostInfo: Codable, Sendable, Equatable {
    public let hostname: String
    public let os: String
    public let arch: String
    public let platform: String
    public let kernel: String
    public let cpuModel: String
    public let cpuCoresLogical: Int
    public let uptimeSeconds: UInt64
    public let agentVersion: String
}

public struct CpuMetrics: Codable, Sendable, Equatable {
    public let usagePercent: Double
    public let perCorePercent: [Double]
    public let load1: Double
    public let load5: Double
    public let load15: Double
}

public struct MemoryMetrics: Codable, Sendable, Equatable {
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let availableBytes: UInt64
    public let usedPercent: Double
    public let swapTotalBytes: UInt64
    public let swapUsedBytes: UInt64
    public let pressure: String
}

public struct DiskMetrics: Codable, Sendable, Equatable, Identifiable {
    public var id: String { mountPoint }
    public let mountPoint: String
    public let device: String
    public let fsType: String
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let usedPercent: Double
    public let readBytesPerSec: UInt64
    public let writeBytesPerSec: UInt64
}

public struct NetworkMetrics: Codable, Sendable, Equatable {
    public let rxBytesPerSec: UInt64
    public let txBytesPerSec: UInt64
    public let rxTotalBytes: UInt64
    public let txTotalBytes: UInt64
    public let primaryInterface: String
}

public struct GpuMetrics: Codable, Sendable, Equatable {
    public let available: Bool
    public let vendor: String?
    public let devices: [GpuDevice]
}

public struct GpuDevice: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { index }
    public let index: Int
    public let name: String
    public let utilizationPercent: Double?
    public let memoryUsedBytes: UInt64?
    public let memoryTotalBytes: UInt64?
    public let temperatureC: Double?
    public let powerWatts: Double?
    public let powerLimitWatts: Double?
}

public struct ThermalMetrics: Codable, Sendable, Equatable {
    public let cpuTempC: Double?
    /// Whole-machine power draw; nil for agents older than 0.1.2 and unsupported hosts.
    public let systemPowerWatts: Double?
    public let socPowerWatts: Double?
    public let cpuPowerWatts: Double?
    public let gpuPowerWatts: Double?
    public let anePowerWatts: Double?
    public let sensors: [ThermalSensor]
}

/// Not identifiable by name: two SSDs of the same kind share one.
public struct ThermalSensor: Codable, Sendable, Equatable {
    public let name: String
    public let tempC: Double
}

public struct DockerMetrics: Codable, Sendable, Equatable {
    public let available: Bool
    public let socket: String?
    public let runningCount: Int
    /// Every container that is not running, so also paused and restarting ones.
    public let stoppedCount: Int
    public let unhealthyCount: Int
    public let containers: [DockerContainer]

    public var pausedCount: Int { containers.count { $0.state == "paused" } }
    public var restartingCount: Int { containers.count { $0.state == "restarting" } }
    /// `stoppedCount` without the containers that are only paused or restarting.
    public var inactiveCount: Int { max(0, stoppedCount - pausedCount - restartingCount) }
}

public struct DockerContainer: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let image: String
    public let state: String
    public let health: String?
    public let statusText: String
    public let cpuPercent: Double?
    public let memoryUsedBytes: UInt64?
    public let memoryLimitBytes: UInt64?
}

public struct ProcessMetrics: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { pid }
    public let pid: Int
    public let name: String
    public let user: String
    public let cpuPercent: Double
    public let memoryBytes: UInt64
    public let command: String
}

public enum MetricFormatting {
    public static func age(since date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return String(localized: "刚刚") }
        if seconds < 3_600 { return String(localized: "\(seconds / 60) 分钟前") }
        if seconds < 86_400 { return String(localized: "\(seconds / 3_600) 小时前") }
        return String(localized: "\(seconds / 86_400) 天前")
    }

    public static func bytes(_ value: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var size = Double(value)
        var idx = 0
        while size >= 1024 && idx < units.count - 1 {
            size /= 1024
            idx += 1
        }
        if idx == 0 {
            return "\(value) B"
        }
        return String(format: size >= 100 ? "%.0f %@" : "%.1f %@", size, units[idx])
    }

    public static func rate(_ bytesPerSec: UInt64) -> String {
        let units = ["B/s", "K/s", "M/s", "G/s"]
        var size = Double(bytesPerSec)
        var idx = 0
        while size >= 1024 && idx < units.count - 1 {
            size /= 1024
            idx += 1
        }
        if idx == 0 {
            return "\(bytesPerSec)B/s"
        }
        return String(format: size >= 100 ? "%.0f%@" : "%.1f%@", size, units[idx])
    }

    public static func uptime(_ seconds: UInt64) -> String {
        let days = seconds / 86_400
        let hours = (seconds % 86_400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 {
            return "\(days)d \(hours)h"
        }
        if hours > 0 {
            return "\(hours)h \(mins)m"
        }
        return "\(mins)m"
    }
}
