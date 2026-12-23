import AppKit
import Foundation
import NodePulseCore
import Observation
import ServiceManagement
import UserNotifications

public enum OverallHealth: Sendable {
    case empty
    case healthy
    case warning
    case critical
}

@MainActor
@Observable
public final class AppState {
    public var nodes: [NodeConfig] = []
    public var settings: AppSettings = AppSettings()
    public var runtimeStates: [UUID: NodeRuntimeState] = [:]
    public var selectedNodeID: UUID?
    public var isPopoverVisible: Bool = false
    public var toastMessage: String?
    public private(set) var toastIsError = false
    public private(set) var isRefreshing = false
    public private(set) var refreshingNodeIDs: Set<UUID> = []
    /// The terminal SSH opens in, with "follow the system default" already resolved. Stored because
    /// every card shows it and the lookup is too slow to repeat on each redraw.
    public private(set) var activeTerminal: TerminalApp = .terminal

    private let configStore: ConfigStore
    private let tokenStore: any TokenStore
    private let client: NodeStreamClient
    private var alertEvaluator = AlertEvaluator()

    private var streamTasks: [UUID: Task<Void, Never>] = [:]
    private var pollTasks: [UUID: Task<Void, Never>] = [:]
    private var isSleeping = false
    private var toastTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []

    public init(
        configStore: ConfigStore = ConfigStore(),
        tokenStore: any TokenStore = KeychainTokenStore(),
        client: NodeStreamClient = NodeStreamClient()
    ) {
        self.configStore = configStore
        self.tokenStore = tokenStore
        self.client = client
        self.nodes = configStore.loadNodes()
        self.settings = configStore.loadSettings()
        updateActiveTerminal()

        for node in nodes {
            runtimeStates[node.id] = NodeRuntimeState()
        }

        installWorkspaceLifecycleObservers()
        restartAllMonitors()
    }

    public var enabledNodes: [NodeConfig] {
        nodes.filter(\.isEnabled)
    }

    public var onlineCount: Int {
        enabledNodes.filter { runtimeStates[$0.id]?.status.isOnline == true }.count
    }

    public var pinnedNode: NodeConfig? {
        enabledNodes.first(where: \.isPinnedInMenuBar) ?? enabledNodes.first
    }

    public var overallHealth: OverallHealth {
        let active = enabledNodes
        guard !active.isEmpty else { return .empty }
        var hasWarning = false
        for node in active {
            guard let state = runtimeStates[node.id] else { continue }
            if case .offline = state.status {
                return .critical
            }
            if let sum = state.effectiveSummary {
                if sum.cpuPercent >= settings.cpuAlertThreshold
                    || sum.maxDiskPercent >= settings.diskAlertThreshold
                    || sum.dockerUnhealthy > 0 {
                    hasWarning = true
                }
            }
        }
        return hasWarning ? .warning : .healthy
    }

    // MARK: - Popover & Lifecycle

    public func setPopoverVisible(_ visible: Bool) {
        guard isPopoverVisible != visible else { return }
        isPopoverVisible = visible
        if visible { updateActiveTerminal() }
        restartAllMonitors()
    }

    public func refreshAllNow() {
        let targets = enabledNodes.map { ($0, tokenStore.loadToken(for: $0.id) ?? "") }
        guard !isRefreshing, !targets.isEmpty else { return }
        isRefreshing = true
        let fullSnapshot = isPopoverVisible
        Task {
            let failedIDs = await withTaskGroup(of: UUID?.self) { group in
                for (node, token) in targets {
                    group.addTask {
                        await self.fetchOnce(node: node, token: token, fullSnapshot: fullSnapshot) ? nil : node.id
                    }
                }
                var failedIDs: Set<UUID> = []
                for await case let id? in group { failedIDs.insert(id) }
                return failedIDs
            }
            isRefreshing = false
            // Nodes deleted during the refresh are left out of the result.
            let remaining = targets.map(\.0).filter(isKnown)
            let failed = remaining.count { failedIDs.contains($0.id) }
            guard !remaining.isEmpty else { return }
            if failed == 0 {
                showToast("已刷新 \(remaining.count) 个节点")
            } else {
                showToast("\(failed)/\(remaining.count) 个节点刷新失败", isError: true)
            }
        }
    }

    /// Refreshes one node, so its result does not wait for or depend on the others.
    public func refreshNow(node: NodeConfig) {
        guard refreshingNodeIDs.insert(node.id).inserted else { return }
        let token = tokenStore.loadToken(for: node.id) ?? ""
        let fullSnapshot = isPopoverVisible
        Task {
            let succeeded = await fetchOnce(node: node, token: token, fullSnapshot: fullSnapshot)
            refreshingNodeIDs.remove(node.id)
            guard isKnown(node) else { return }
            if succeeded {
                showToast("已刷新 \(node.name)")
            } else {
                showToast("\(node.name) 刷新失败", isError: true)
            }
        }
    }

    public func shutdown() async {
        cancelAllTasks()
        await client.stopAllTunnels()
    }

    // MARK: - Node & Settings Management

    public func token(for nodeID: UUID) -> String {
        tokenStore.loadToken(for: nodeID) ?? ""
    }

    public func upsertNode(_ node: NodeConfig, token: String?) {
        let updated = node
        if updated.isPinnedInMenuBar {
            for idx in nodes.indices where nodes[idx].id != updated.id {
                nodes[idx].isPinnedInMenuBar = false
            }
        }

        if let idx = nodes.firstIndex(where: { $0.id == updated.id }) {
            nodes[idx] = updated
        } else {
            nodes.append(updated)
            runtimeStates[updated.id] = NodeRuntimeState()
        }

        if let token, !token.isEmpty {
            try? tokenStore.saveToken(token, for: updated.id)
        }
        configStore.saveNodes(nodes)
        restartMonitor(for: updated)
    }

    public func deleteNode(id: UUID) {
        cancelTasks(for: id)
        nodes.removeAll { $0.id == id }
        runtimeStates.removeValue(forKey: id)
        if selectedNodeID == id {
            selectedNodeID = nil
        }
        tokenStore.deleteToken(for: id)
        configStore.saveNodes(nodes)
        Task { await client.stopTunnel(for: id) }
    }

    public func togglePin(nodeID: UUID) {
        for idx in nodes.indices {
            if nodes[idx].id == nodeID {
                nodes[idx].isPinnedInMenuBar.toggle()
            } else {
                nodes[idx].isPinnedInMenuBar = false
            }
        }
        configStore.saveNodes(nodes)
        restartAllMonitors()
    }

    public func updateSettings(_ transform: (inout AppSettings) -> Void) {
        let oldLaunch = settings.launchAtLogin
        transform(&settings)
        configStore.saveSettings(settings)
        updateActiveTerminal()
        if settings.launchAtLogin != oldLaunch {
            applyLaunchAtLogin(settings.launchAtLogin)
        }
        restartAllMonitors()
    }

    public func testConnection(node: NodeConfig, token: String) async -> Result<String, Error> {
        do {
            let (summary, rtt) = try await client.probe(node: node, token: token)
            return .success("连接成功：\(summary.hostname)（\(summary.os)/\(summary.arch)，\(rtt) ms）")
        } catch {
            return .failure(error)
        }
    }

    // MARK: - Quick Actions

    private func updateActiveTerminal() {
        let resolved = QuickActionRunner.resolveTerminal(settings.terminalApp)
        if activeTerminal != resolved { activeTerminal = resolved }
    }

    public func openSSH(for node: NodeConfig) {
        do {
            updateActiveTerminal()
            let terminal = activeTerminal
            try QuickActionRunner.openSSH(target: node.effectiveSSHTarget, terminal: terminal)
            showToast(terminal.canRunCommands
                ? "已在 \(terminal.title) 打开 SSH"
                : "SSH 命令已复制，请在 \(terminal.title) 中粘贴")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    public func copyAddress(for node: NodeConfig) {
        let addr = node.connection.copyableAddress
        QuickActionRunner.copyToClipboard(addr)
        showToast("已复制：\(addr)")
    }

    public func copySSHCommand(for node: NodeConfig) {
        do {
            let cmd = try QuickActionRunner.buildSSHCommand(target: node.effectiveSSHTarget)
            QuickActionRunner.copyToClipboard(cmd)
            showToast("已复制 SSH 命令")
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    public func showToast(_ message: String, isError: Bool = false) {
        toastIsError = isError
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(isError ? 5 : 2.2))
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }

    // MARK: - Monitoring Scheduler

    private func restartAllMonitors() {
        cancelAllTasks()
        guard !isSleeping else { return }
        for node in enabledNodes {
            restartMonitor(for: node)
        }
    }

    private func restartMonitor(for node: NodeConfig) {
        cancelTasks(for: node.id)
        guard node.isEnabled, !isSleeping else { return }

        if runtimeStates[node.id] == nil {
            runtimeStates[node.id] = NodeRuntimeState()
        }

        let token = tokenStore.loadToken(for: node.id) ?? ""
        if isPopoverVisible {
            startSSEMonitor(node: node, token: token)
        } else {
            startBackgroundPoll(node: node, token: token)
        }
    }

    private func startSSEMonitor(node: NodeConfig, token: String) {
        let interval = settings.activeStreamSeconds
        streamTasks[node.id] = Task { [weak self] in
            guard let self else { return }
            var backoffSecs = 1.0
            while !Task.isCancelled {
                await MainActor.run {
                    if self.runtimeStates[node.id]?.effectiveSummary == nil {
                        self.runtimeStates[node.id]?.status = .connecting
                    }
                }
                do {
                    try await self.client.stream(node: node, token: token, intervalSeconds: interval) { message in
                        await MainActor.run {
                            self.handleStreamMessage(node: node, message: message)
                        }
                    }
                    backoffSecs = 1.0
                } catch {
                    if Task.isCancelled { break }
                    await MainActor.run {
                        self.markOffline(node: node, reason: OfflineReason(error: error))
                    }
                    try? await Task.sleep(for: .seconds(backoffSecs))
                    backoffSecs = min(backoffSecs * 2.0, 30.0)
                }
            }
        }
    }

    private func startBackgroundPoll(node: NodeConfig, token: String) {
        let interval = (settings.menuBarDisplayMode == .pinnedSummary && node.id == pinnedNode?.id)
            ? max(2.0, settings.pinnedPollSeconds)
            : max(5.0, settings.backgroundPollSeconds)

        pollTasks[node.id] = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.fetchOnce(node: node, token: token, fullSnapshot: false)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    @discardableResult
    private func fetchOnce(node: NodeConfig, token: String, fullSnapshot: Bool) async -> Bool {
        do {
            if fullSnapshot {
                let (snap, rtt) = try await client.fetchSnapshot(node: node, token: token)
                applySnapshot(node: node, snapshot: snap, rttMs: rtt)
            } else {
                let (summary, rtt) = try await client.fetchSummary(node: node, token: token)
                applySummary(node: node, summary: summary, rttMs: rtt)
            }
            return true
        } catch {
            if !Task.isCancelled {
                markOffline(node: node, reason: OfflineReason(error: error))
            }
            return false
        }
    }

    /// A request can finish after its node was deleted. Its result must not bring the node's state back.
    private func isKnown(_ node: NodeConfig) -> Bool {
        nodes.contains { $0.id == node.id }
    }

    private func handleStreamMessage(node: NodeConfig, message: NodeStreamMessage) {
        guard isKnown(node) else { return }
        switch message {
        case .bootstrap(let boot, let rttMs):
            var state = runtimeStates[node.id] ?? NodeRuntimeState()
            state.status = .online
            state.rttMs = rttMs
            state.snapshot = boot.snapshot
            state.summary = boot.snapshot.toSummary()
            state.history = boot.history
            state.lastUpdated = Date()
            state.snapshotUpdated = state.lastUpdated
            runtimeStates[node.id] = state
            evaluateAlerts(for: node, state: state)

        case .snapshot(let snap):
            applySnapshot(node: node, snapshot: snap, rttMs: runtimeStates[node.id]?.rttMs)
        }
    }

    private func applySnapshot(node: NodeConfig, snapshot: TelemetrySnapshot, rttMs: Int?) {
        guard isKnown(node) else { return }
        var state = runtimeStates[node.id] ?? NodeRuntimeState()
        state.status = .online
        if let rttMs { state.rttMs = rttMs }
        state.snapshot = snapshot
        state.summary = snapshot.toSummary()
        state.lastUpdated = Date()
        state.snapshotUpdated = state.lastUpdated

        let point = snapshot.toHistoryPoint()
        if state.history.last?.timestamp != point.timestamp {
            state.history.append(point)
            if state.history.count > 120 {
                state.history.removeFirst(state.history.count - 120)
            }
        }
        runtimeStates[node.id] = state
        evaluateAlerts(for: node, state: state)
    }

    private func applySummary(node: NodeConfig, summary: SummaryResponse, rttMs: Int) {
        guard isKnown(node) else { return }
        var state = runtimeStates[node.id] ?? NodeRuntimeState()
        state.status = .online
        state.rttMs = rttMs
        state.summary = summary
        state.lastUpdated = Date()
        runtimeStates[node.id] = state
        evaluateAlerts(for: node, state: state)
    }

    private func markOffline(node: NodeConfig, reason: OfflineReason) {
        guard isKnown(node) else { return }
        var state = runtimeStates[node.id] ?? NodeRuntimeState()
        state.status = .offline(reason)
        runtimeStates[node.id] = state
        evaluateAlerts(for: node, state: state)
    }

    private func evaluateAlerts(for node: NodeConfig, state: NodeRuntimeState) {
        let alerts = alertEvaluator.evaluate(node: node, state: state, settings: settings)
        guard !alerts.isEmpty, Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        for alert in alerts {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default
            let req = UNNotificationRequest(
                identifier: "\(alert.nodeID.uuidString)-\(alert.kind.rawValue)",
                content: content,
                trigger: nil
            )
            center.add(req)
        }
    }

    private func cancelTasks(for nodeID: UUID) {
        streamTasks.removeValue(forKey: nodeID)?.cancel()
        pollTasks.removeValue(forKey: nodeID)?.cancel()
    }

    private func cancelAllTasks() {
        for task in streamTasks.values { task.cancel() }
        for task in pollTasks.values { task.cancel() }
        streamTasks.removeAll()
        pollTasks.removeAll()
    }

    private func applyLaunchAtLogin(_ enabled: Bool) {
        guard Bundle.main.bundleIdentifier != nil else { return }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            showToast("开机自启设置失败：\(error.localizedDescription)", isError: true)
        }
    }

    private func installWorkspaceLifecycleObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isSleeping = true
                self?.cancelAllTasks()
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isSleeping = false
                self?.restartAllMonitors()
            }
        }
        workspaceObservers = [sleepObs, wakeObs]
    }
}
