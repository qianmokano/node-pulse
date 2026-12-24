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

/// Alerts once when a problem starts, then only reminds while it lasts. The cooldown limits problems that
/// keep coming and going.
/// Being offline and high CPU must also last, because one failed request or a short spike is normal.
public struct AlertEvaluator: Sendable {
    private struct Key: Hashable {
        let nodeID: UUID
        let kind: AlertKind
    }

    private let cooldownSeconds: TimeInterval
    private let reminderSeconds: TimeInterval
    private let sustainedSeconds: TimeInterval
    private var lastFired: [Key: Date] = [:]
    /// Ongoing problems that were already alerted.
    private var alerted: Set<Key> = []
    /// When each ongoing condition was first seen.
    private var activeSince: [Key: Date] = [:]

    /// With `sustainedSeconds` above zero, a condition also needs at least two results in a row.
    public init(
        cooldownSeconds: TimeInterval = 600,
        reminderSeconds: TimeInterval = 6 * 3600,
        sustainedSeconds: TimeInterval = 15
    ) {
        self.cooldownSeconds = cooldownSeconds
        self.reminderSeconds = reminderSeconds
        self.sustainedSeconds = sustainedSeconds
    }

    /// Call after the Mac wakes: results from before sleep say nothing about now.
    public mutating func restartTiming() {
        activeSince.removeAll()
    }

    /// Call when a node is deleted or points to another machine.
    public mutating func forget(nodeID: UUID) {
        lastFired = lastFired.filter { $0.key.nodeID != nodeID }
        endProblems(nodeID: nodeID)
    }

    private mutating func endProblems(nodeID: UUID) {
        activeSince = activeSince.filter { $0.key.nodeID != nodeID }
        alerted = alerted.filter { $0.nodeID != nodeID }
    }

    public mutating func evaluate(
        node: NodeConfig,
        state: NodeRuntimeState,
        settings: AppSettings,
        now: Date = Date()
    ) -> [NodeAlert] {
        guard settings.alertsEnabled, node.isEnabled else {
            endProblems(nodeID: node.id)
            return []
        }
        var emitted: [NodeAlert] = []

        if case .offline(let reason) = state.status {
            _ = shouldFire(false, nodeID: node.id, kind: .highCPU, now: now)
            if shouldFire(true, nodeID: node.id, kind: .offline, for: sustainedSeconds, now: now) {
                emitted.append(NodeAlert(
                    nodeID: node.id,
                    nodeName: node.name,
                    kind: .offline,
                    title: String(localized: "\(node.name) 已离线"),
                    body: reason.message
                ))
            }
            return emitted
        }

        _ = shouldFire(false, nodeID: node.id, kind: .offline, now: now)
        guard let summary = state.effectiveSummary else { return emitted }

        let isCPUHigh = summary.cpuPercent >= settings.cpuAlertThreshold
        if shouldFire(isCPUHigh, nodeID: node.id, kind: .highCPU, for: sustainedSeconds, now: now) {
            emitted.append(NodeAlert(
                nodeID: node.id,
                nodeName: node.name,
                kind: .highCPU,
                title: String(localized: "\(node.name) CPU 负载过高"),
                body: String(localized: "当前 CPU 占用 \(summary.cpuPercent, specifier: "%.1f")%（阈值 \(settings.cpuAlertThreshold, specifier: "%.0f")%）")
            ))
        }

        // Old values neither start nor end a problem.
        let isDiskFull = summary.maxDiskPercent >= settings.diskAlertThreshold
        if summary.disksStale != true, shouldFire(isDiskFull, nodeID: node.id, kind: .highDisk, now: now) {
            emitted.append(NodeAlert(
                nodeID: node.id,
                nodeName: node.name,
                kind: .highDisk,
                title: String(localized: "\(node.name) 磁盘空间告警"),
                body: String(localized: "最高挂载点占用 \(summary.maxDiskPercent, specifier: "%.1f")%（阈值 \(settings.diskAlertThreshold, specifier: "%.0f")%）")
            ))
        }

        if summary.dockerStale != true,
           shouldFire(summary.dockerUnhealthy > 0, nodeID: node.id, kind: .dockerUnhealthy, now: now) {
            emitted.append(NodeAlert(
                nodeID: node.id,
                nodeName: node.name,
                kind: .dockerUnhealthy,
                title: String(localized: "\(node.name) Docker 容器异常"),
                body: String(localized: "存在 \(summary.dockerUnhealthy) 个 unhealthy 容器")
            ))
        }

        return emitted
    }

    /// Call for every result, also when the problem is absent, so that its end is noticed.
    private mutating func shouldFire(
        _ isActive: Bool,
        nodeID: UUID,
        kind: AlertKind,
        for minimumSeconds: TimeInterval = 0,
        now: Date
    ) -> Bool {
        let key = Key(nodeID: nodeID, kind: kind)
        guard isActive else {
            activeSince.removeValue(forKey: key)
            alerted.remove(key)
            return false
        }
        let since = activeSince[key] ?? now
        activeSince[key] = since
        guard now.timeIntervalSince(since) >= minimumSeconds else { return false }

        let pause = alerted.contains(key) ? reminderSeconds : cooldownSeconds
        if let previous = lastFired[key], now.timeIntervalSince(previous) < pause {
            return false
        }
        lastFired[key] = now
        alerted.insert(key)
        return true
    }
}
