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
        restartAllMonitors()
    }

    public func refreshAllNow() {
        let targets = enabledNodes.map { ($0, tokenStore.loadToken(for: $0.id) ?? "") }
        guard !isRefreshing, !targets.isEmpty else { return }
        isRefreshing = true
        let fullSnapshot = isPopoverVisible
        Task {
            let failed = await withTaskGroup(of: Bool.self) { group in
                for (node, token) in targets {
                    group.addTask {
                        await self.fetchOnce(node: node, token: token, fullSnapshot: fullSnapshot)
                    }
                }
                var failed = 0
                for await succeeded in group where !succeeded { failed += 1 }
                return failed
            }
            isRefreshing = false
            if failed == 0 {
                showToast("已刷新 \(targets.count) 个节点")
            } else {
                showToast("\(failed)/\(targets.count) 个节点刷新失败", isError: true)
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

    /// The terminal SSH opens in, with "follow the system default" already resolved.
    public var activeTerminal: TerminalApp {
        QuickActionRunner.resolveTerminal(settings.terminalApp)
    }

    public func openSSH(for node: NodeConfig) {
        do {
            let terminal = activeTerminal
            try QuickActionRunner.openSSH(target: node.effectiveSSHTarget, terminal: terminal)
            showToast("已在 \(terminal.title) 打开 SSH")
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
                        self.markOffline(node: node, reason: error.localizedDescription)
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
                markOffline(node: node, reason: error.localizedDescription)
            }
            return false
        }
    }

    private func handleStreamMessage(node: NodeConfig, message: NodeStreamMessage) {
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
        var state = runtimeStates[node.id] ?? NodeRuntimeState()
        state.status = .online
        state.rttMs = rttMs
        state.summary = summary
        state.lastUpdated = Date()
        runtimeStates[node.id] = state
        evaluateAlerts(for: node, state: state)
    }

    private func markOffline(node: NodeConfig, reason: String) {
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
