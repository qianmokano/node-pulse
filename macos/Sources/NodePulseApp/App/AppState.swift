import AppKit
import Foundation
import NodePulseCore
import Observation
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
    /// Where the node list was moved at launch if it could not be read.
    public private(set) var invalidNodesFile: URL?
    /// Set while the last change could not be written to disk.
    public private(set) var saveError: String?
    /// Why the app does not start at login although the user asked for it.
    public private(set) var loginItemMessage: String?
    public let updates = UpdateController()
    public let language = LanguageController()

    private let configStore: ConfigStore
    private let tokenStore: any TokenStore
    private let client: NodeStreamClient
    private let loginItem: LoginItem
    private var alertEvaluator = AlertEvaluator()

    private var streamTasks: [UUID: Task<Void, Never>] = [:]
    private var pollTasks: [UUID: Task<Void, Never>] = [:]
    /// Bumped by every edit, so results requested with an older address or token can be told apart.
    private var nodeRevisions: [UUID: Int] = [:]
    private var streamRetryDelays: [UUID: Double] = [:]
    /// Streams that have delivered data on their current connection. A successful refresh reconnects
    /// all others, which are waiting to retry or stuck connecting.
    private var liveStreamIDs: Set<UUID> = []
    private var openingSSHNodeIDs: Set<UUID> = []
    private var isSleeping = false
    private var toastTask: Task<Void, Never>?
    private var workspaceObservers: [NSObjectProtocol] = []

    public init(
        configStore: ConfigStore = ConfigStore(),
        tokenStore: any TokenStore = KeychainTokenStore(),
        client: NodeStreamClient = NodeStreamClient(),
        loginItem: LoginItem = .system
    ) {
        self.configStore = configStore
        self.tokenStore = tokenStore
        self.client = client
        self.loginItem = loginItem
        (self.nodes, self.invalidNodesFile) = configStore.loadNodesKeepingInvalidFile()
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
                // Disks or containers that cannot be read are a problem of their own.
                if sum.disksStale == true || sum.dockerStale == true
                    || sum.cpuPercent >= settings.cpuAlertThreshold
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
        let targets = enabledNodes.map(makeTarget)
        guard !isRefreshing, !targets.isEmpty else { return }
        isRefreshing = true
        let fullSnapshot = isPopoverVisible
        Task {
            let failedIDs = await withTaskGroup(of: UUID?.self) { group in
                for target in targets {
                    group.addTask {
                        await self.fetchOnce(target, fullSnapshot: fullSnapshot) ? nil : target.node.id
                    }
                }
                var failedIDs: Set<UUID> = []
                for await case let id? in group { failedIDs.insert(id) }
                return failedIDs
            }
            isRefreshing = false
            // Nodes deleted or edited during the refresh are left out of the result.
            let remaining = targets.filter(isCurrent)
            let failed = remaining.count { failedIDs.contains($0.node.id) }
            for target in remaining where !failedIDs.contains(target.node.id) {
                reconnectIdleStream(for: target.node)
            }
            guard !remaining.isEmpty else { return }
            if failed == 0 {
                showToast(String(localized: "已刷新 \(remaining.count) 个节点"))
            } else {
                showToast(String(localized: "\(failed)/\(remaining.count) 个节点刷新失败"), isError: true)
            }
        }
    }

    /// Refreshes one node, so its result does not wait for or depend on the others.
    public func refreshNow(node: NodeConfig) {
        guard refreshingNodeIDs.insert(node.id).inserted else { return }
        let target = makeTarget(for: node)
        let fullSnapshot = isPopoverVisible
        Task {
            let succeeded = await fetchOnce(target, fullSnapshot: fullSnapshot)
            // After an edit, the node's refreshing state belongs to a newer request.
            guard isCurrent(target) else { return }
            refreshingNodeIDs.remove(node.id)
            if succeeded {
                reconnectIdleStream(for: node)
                showToast(String(localized: "已刷新 \(node.name)"))
            } else {
                showToast(String(localized: "\(node.name) 刷新失败"), isError: true)
            }
        }
    }

    public func shutdown() async {
        cancelAllTasks()
        await client.stopAllTunnels()
    }

    /// For app termination, which does not wait for async work. The task is detached because the
    /// main actor is blocked here.
    public func shutdownAndWait() {
        cancelAllTasks()
        let done = DispatchSemaphore(value: 0)
        Task.detached { [client] in
            await client.stopAllTunnels()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 1.5)
    }

    // MARK: - Node & Settings Management

    public func token(for nodeID: UUID) -> String {
        tokenStore.loadToken(for: nodeID) ?? ""
    }

    private func storeToken(_ token: String, for nodeID: UUID) throws {
        if token.isEmpty {
            tokenStore.deleteToken(for: nodeID)
        } else {
            try tokenStore.saveToken(token, for: nodeID)
        }
    }

    /// A nil token keeps the stored one, an empty token deletes it.
    /// Throws without changing anything if the token or the node cannot be stored.
    public func upsertNode(_ updated: NodeConfig, token: String?) throws {
        let existing = nodes.first { $0.id == updated.id }
        var newNodes = nodes
        if updated.isPinnedInMenuBar {
            for idx in newNodes.indices { newNodes[idx].isPinnedInMenuBar = false }
        }
        if let idx = newNodes.firstIndex(where: { $0.id == updated.id }) {
            newNodes[idx] = updated
        } else {
            newNodes.append(updated)
        }

        let previousToken = token == nil ? nil : tokenStore.loadToken(for: updated.id)
        if let token { try storeToken(token, for: updated.id) }
        do {
            try saveNodes(newNodes)
        } catch {
            if token != nil { try? storeToken(previousToken ?? "", for: updated.id) }
            throw error
        }

        // The old values and history may describe another machine.
        if existing?.connection != updated.connection {
            runtimeStates[updated.id] = NodeRuntimeState()
            alertEvaluator.forget(nodeID: updated.id)
        }
        nodeRevisions[updated.id, default: 0] += 1
        refreshingNodeIDs.remove(updated.id)
        restartMonitor(for: updated)
        // A changed SSH address replaces its own tunnel, but nothing else ends one no longer in use.
        if !updated.isEnabled || !updated.connection.usesSSHTunnel {
            Task { await client.stopTunnel(for: updated.id) }
        }
    }

    public func deleteNode(id: UUID) {
        guard saveOrReport(nodes.filter { $0.id != id }) else { return }
        cancelTasks(for: id)
        runtimeStates.removeValue(forKey: id)
        nodeRevisions.removeValue(forKey: id)
        refreshingNodeIDs.remove(id)
        alertEvaluator.forget(nodeID: id)
        if selectedNodeID == id {
            selectedNodeID = nil
        }
        tokenStore.deleteToken(for: id)
        Task { await client.stopTunnel(for: id) }
    }

    public func togglePin(nodeID: UUID) {
        var newNodes = nodes
        for idx in newNodes.indices {
            if newNodes[idx].id == nodeID {
                newNodes[idx].isPinnedInMenuBar.toggle()
            } else {
                newNodes[idx].isPinnedInMenuBar = false
            }
        }
        guard saveOrReport(newNodes) else { return }
        restartAllMonitors()
    }

    public func updateSettings(_ transform: (inout AppSettings) -> Void) {
        let previous = settings
        transform(&settings)
        saveSettings()
        updateActiveTerminal()
        // Other settings are read when they are used, so they need not interrupt live connections.
        if settings.activeStreamSeconds != previous.activeStreamSeconds
            || settings.backgroundPollSeconds != previous.backgroundPollSeconds
            || settings.pinnedPollSeconds != previous.pinnedPollSeconds
            || settings.menuBarDisplayMode != previous.menuBarDisplayMode {
            restartAllMonitors()
        }
    }

    /// The setting always shows the state macOS reports, not the one that was asked for.
    public func setLaunchAtLogin(_ enabled: Bool) {
        loginItemMessage = nil
        guard loginItem.status() != .unavailable else {
            loginItemMessage = String(localized: "只有打包后的 App 才能设置开机自启")
            return
        }
        do {
            try loginItem.setEnabled(enabled)
        } catch {
            loginItemMessage = String(localized: "开机自启设置失败：\(error.localizedDescription)")
        }
        if enabled, loginItem.status() == .needsApproval {
            loginItemMessage = String(localized: "请在“系统设置 › 通用 › 登录项”中允许 NodePulse")
        }
        syncLaunchAtLogin()
    }

    /// Call when settings become visible, since the user can change this in System Settings.
    public func syncLaunchAtLogin() {
        let status = loginItem.status()
        guard status != .unavailable else { return }
        let isEnabled = status == .enabled
        if isEnabled { loginItemMessage = nil }
        guard settings.launchAtLogin != isEnabled else { return }
        settings.launchAtLogin = isEnabled
        saveSettings()
    }

    private func saveSettings() {
        do {
            try configStore.saveSettings(settings)
            saveError = nil
        } catch {
            reportSaveError(error)
        }
    }

    /// Changes `nodes` only if they could be saved, so that a change does not vanish at the next launch.
    private func saveNodes(_ newNodes: [NodeConfig]) throws {
        try configStore.saveNodes(newNodes)
        nodes = newNodes
        saveError = nil
    }

    private func saveOrReport(_ newNodes: [NodeConfig]) -> Bool {
        do {
            try saveNodes(newNodes)
            return true
        } catch {
            reportSaveError(error)
            return false
        }
    }

    private func reportSaveError(_ error: any Error) {
        let message = String(localized: "配置保存失败：\(error.localizedDescription)")
        saveError = message
        showToast(message, isError: true)
    }

    public func testConnection(node: NodeConfig, token: String) async -> Result<String, Error> {
        do {
            let (summary, rtt) = try await client.probe(node: node, token: token)
            return .success(String(localized: "连接成功：\(summary.hostname)（\(summary.os)/\(summary.arch)，\(rtt) ms）"))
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
        // Repeated clicks while macOS asks for permission must not open several windows afterwards.
        guard openingSSHNodeIDs.insert(node.id).inserted else {
            showToast(String(localized: "正在等待 \(activeTerminal.title) 响应，请检查是否有授权提示"))
            return
        }
        updateActiveTerminal()
        let terminal = activeTerminal
        Task {
            defer { openingSSHNodeIDs.remove(node.id) }
            do {
                try await QuickActionRunner.openSSH(target: node.effectiveSSHTarget, terminal: terminal)
                showToast(terminal.canRunCommands
                    ? String(localized: "已在 \(terminal.title) 打开 SSH")
                    : String(localized: "SSH 命令已复制，请在 \(terminal.title) 中粘贴"))
            } catch {
                showToast(error.localizedDescription, isError: true)
            }
        }
    }

    public func copyAddress(for node: NodeConfig) {
        let addr = node.connection.copyableAddress
        QuickActionRunner.copyToClipboard(addr)
        showToast(String(localized: "已复制：\(addr)"))
    }

    public func copySSHCommand(for node: NodeConfig) {
        do {
            let cmd = try QuickActionRunner.buildSSHCommand(target: node.effectiveSSHTarget)
            QuickActionRunner.copyToClipboard(cmd)
            showToast(String(localized: "已复制 SSH 命令"))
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

        let target = makeTarget(for: node)
        if isPopoverVisible {
            startSSEMonitor(target)
        } else {
            startBackgroundPoll(target)
        }
    }

    private func reconnectIdleStream(for node: NodeConfig) {
        guard streamTasks[node.id] != nil, !liveStreamIDs.contains(node.id) else { return }
        restartMonitor(for: node)
    }

    private func startSSEMonitor(_ target: MonitorTarget) {
        let node = target.node
        let interval = settings.activeStreamSeconds
        streamTasks[node.id] = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await MainActor.run {
                    if self.runtimeStates[node.id]?.effectiveSummary == nil {
                        self.runtimeStates[node.id]?.status = .connecting
                    }
                }
                do {
                    try await self.client.stream(node: node, token: target.token, intervalSeconds: interval) { message in
                        await MainActor.run {
                            self.handleStreamMessage(target, message: message)
                        }
                    }
                } catch {
                    if Task.isCancelled { break }
                    self.markOffline(target, reason: OfflineReason(error: error))
                }
                // Also wait after a stream that ended normally, or a server that closes every
                // connection would be hit in a tight loop. Received data resets the delay.
                // Once cancelled, the live state belongs to the monitor that replaced this one.
                if Task.isCancelled { break }
                self.liveStreamIDs.remove(node.id)
                let delay = self.streamRetryDelays[node.id] ?? 1
                self.streamRetryDelays[node.id] = min(delay * 2, 30)
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    private func startBackgroundPoll(_ target: MonitorTarget) {
        let node = target.node
        let interval = (settings.menuBarDisplayMode == .pinnedSummary && node.id == pinnedNode?.id)
            ? max(2.0, settings.pinnedPollSeconds)
            : max(5.0, settings.backgroundPollSeconds)

        pollTasks[node.id] = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await self.fetchOnce(target, fullSnapshot: false)
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    @discardableResult
    private func fetchOnce(_ target: MonitorTarget, fullSnapshot: Bool) async -> Bool {
        do {
            if fullSnapshot {
                let (snap, rtt) = try await client.fetchSnapshot(node: target.node, token: target.token)
                applySnapshot(target, snapshot: snap, rttMs: rtt)
            } else {
                let (summary, rtt) = try await client.fetchSummary(node: target.node, token: target.token)
                applySummary(target, summary: summary, rttMs: rtt)
            }
            // An agent that only repeats old values has answered, but not refreshed anything.
            return runtimeStates[target.node.id]?.status.isOnline == true
        } catch {
            if !Task.isCancelled {
                markOffline(target, reason: OfflineReason(error: error))
            }
            return false
        }
    }

    /// What a request is sent with, and the node revision that was read from.
    private struct MonitorTarget: Sendable {
        let node: NodeConfig
        let token: String
        let revision: Int
    }

    private func makeTarget(for node: NodeConfig) -> MonitorTarget {
        MonitorTarget(
            node: node,
            token: tokenStore.loadToken(for: node.id) ?? "",
            revision: nodeRevisions[node.id] ?? 0
        )
    }

    /// A request can finish after its node was deleted or edited. Its result must not bring a deleted
    /// node's state back, or describe the new address and token with an answer from the old ones.
    private func isCurrent(_ target: MonitorTarget) -> Bool {
        nodes.contains { $0.id == target.node.id } && (nodeRevisions[target.node.id] ?? 0) == target.revision
    }

    private func handleStreamMessage(_ target: MonitorTarget, message: NodeStreamMessage) {
        guard isCurrent(target) else { return }
        let node = target.node
        streamRetryDelays.removeValue(forKey: node.id)
        liveStreamIDs.insert(node.id)
        switch message {
        case .bootstrap(let boot, let rttMs):
            var state = runtimeStates[node.id] ?? NodeRuntimeState()
            state.recordData(timestamp: boot.snapshot.timestamp)
            state.rttMs = rttMs
            state.snapshot = boot.snapshot
            state.summary = boot.snapshot.toSummary()
            state.history = boot.history
            state.snapshotUpdated = state.lastUpdated
            runtimeStates[node.id] = state
            evaluateAlerts(for: node, state: state)

        case .snapshot(let snap):
            applySnapshot(target, snapshot: snap, rttMs: runtimeStates[node.id]?.rttMs)
        }
    }

    private func applySnapshot(_ target: MonitorTarget, snapshot: TelemetrySnapshot, rttMs: Int?) {
        guard isCurrent(target) else { return }
        let node = target.node
        var state = runtimeStates[node.id] ?? NodeRuntimeState()
        state.recordData(timestamp: snapshot.timestamp)
        if let rttMs { state.rttMs = rttMs }
        state.snapshot = snapshot
        state.summary = snapshot.toSummary()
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

    private func applySummary(_ target: MonitorTarget, summary: SummaryResponse, rttMs: Int) {
        guard isCurrent(target) else { return }
        let node = target.node
        var state = runtimeStates[node.id] ?? NodeRuntimeState()
        state.recordData(timestamp: summary.timestamp)
        state.rttMs = rttMs
        state.summary = summary
        runtimeStates[node.id] = state
        evaluateAlerts(for: node, state: state)
    }

    private func markOffline(_ target: MonitorTarget, reason: OfflineReason) {
        guard isCurrent(target) else { return }
        let node = target.node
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
        streamRetryDelays.removeValue(forKey: nodeID)
        liveStreamIDs.remove(nodeID)
    }

    private func cancelAllTasks() {
        for task in streamTasks.values { task.cancel() }
        for task in pollTasks.values { task.cancel() }
        streamTasks.removeAll()
        pollTasks.removeAll()
        streamRetryDelays.removeAll()
        liveStreamIDs.removeAll()
    }

    func handleSleep() {
        isSleeping = true
        cancelAllTasks()
    }

    /// Connections of ssh often die during sleep, but ssh needs up to 45 seconds to notice, and every
    /// request through it fails until then. New tunnels work at once.
    func handleWake() async {
        // Cleared first, so that falling asleep again meanwhile is not undone.
        isSleeping = false
        await client.stopAllTunnels()
        alertEvaluator.restartTiming()
        restartAllMonitors()
    }

    private func installWorkspaceLifecycleObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let sleepObs = nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.handleSleep()
            }
        }
        let wakeObs = nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                await self?.handleWake()
            }
        }
        workspaceObservers = [sleepObs, wakeObs]
    }
}
