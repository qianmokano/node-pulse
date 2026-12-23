import Foundation

public enum AlertKind: String, Sendable, Hashable {
    case offline
    case highCPU
    case highDisk
    case dockerUnhealthy
}

public struct NodeAlert: Sendable, Equatable {
    public let nodeID: UUID
    public let nodeName: String
    public let kind: AlertKind
    public let title: String
    public let body: String

    public init(nodeID: UUID, nodeName: String, kind: AlertKind, title: String, body: String) {
        self.nodeID = nodeID
        self.nodeName = nodeName
        self.kind = kind
        self.title = title
        self.body = body
    }
}

/// Evaluates threshold and offline alerts with per-(node, kind) cooldown to prevent spam.
public struct AlertEvaluator: Sendable {
    private struct Key: Hashable {
        let nodeID: UUID
        let kind: AlertKind
    }

    private let cooldownSeconds: TimeInterval
    private var lastFired: [Key: Date] = [:]

    public init(cooldownSeconds: TimeInterval = 600) {
        self.cooldownSeconds = cooldownSeconds
    }

    public mutating func evaluate(
        node: NodeConfig,
        state: NodeRuntimeState,
        settings: AppSettings,
        now: Date = Date()
    ) -> [NodeAlert] {
        guard settings.alertsEnabled, node.isEnabled else { return [] }
        var emitted: [NodeAlert] = []

        if case .offline(let reason) = state.status {
            if shouldFire(nodeID: node.id, kind: .offline, now: now) {
                emitted.append(NodeAlert(
                    nodeID: node.id,
                    nodeName: node.name,
                    kind: .offline,
                    title: "\(node.name) 已离线",
                    body: reason.message
                ))
            }
            return emitted
        }

        guard let summary = state.effectiveSummary else { return emitted }

        if summary.cpuPercent >= settings.cpuAlertThreshold,
           shouldFire(nodeID: node.id, kind: .highCPU, now: now) {
            emitted.append(NodeAlert(
                nodeID: node.id,
                nodeName: node.name,
                kind: .highCPU,
                title: "\(node.name) CPU 负载过高",
                body: String(format: "当前 CPU 占用 %.1f%%（阈值 %.0f%%）", summary.cpuPercent, settings.cpuAlertThreshold)
            ))
        }

        if summary.maxDiskPercent >= settings.diskAlertThreshold,
           shouldFire(nodeID: node.id, kind: .highDisk, now: now) {
            emitted.append(NodeAlert(
                nodeID: node.id,
                nodeName: node.name,
                kind: .highDisk,
                title: "\(node.name) 磁盘空间告警",
                body: String(format: "最高挂载点占用 %.1f%%（阈值 %.0f%%）", summary.maxDiskPercent, settings.diskAlertThreshold)
            ))
        }

        if summary.dockerUnhealthy > 0,
           shouldFire(nodeID: node.id, kind: .dockerUnhealthy, now: now) {
            emitted.append(NodeAlert(
                nodeID: node.id,
                nodeName: node.name,
                kind: .dockerUnhealthy,
                title: "\(node.name) Docker 容器异常",
                body: "存在 \(summary.dockerUnhealthy) 个 unhealthy 容器"
            ))
        }

        return emitted
    }

    private mutating func shouldFire(nodeID: UUID, kind: AlertKind, now: Date) -> Bool {
        let key = Key(nodeID: nodeID, kind: kind)
        if let prev = lastFired[key], now.timeIntervalSince(prev) < cooldownSeconds {
            return false
        }
        lastFired[key] = now
        return true
    }
}
