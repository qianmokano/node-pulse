import AppKit
import NodePulseCore
import SwiftUI

struct PopoverRootView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @State private var showingAddSheet = false
    @State private var editingNode: NodeConfig?
    @State private var showingTailscaleImport = false
    @State private var showingAgentInstaller = false
    @State private var deletingNode: NodeConfig?
    @State private var headerHeight: CGFloat = 48
    @State private var cardsHeight: CGFloat?

    private var popoverHeight: CGFloat {
        if appState.selectedNodeID != nil {
            return 580
        }
        if appState.nodes.isEmpty {
            return 340
        }
        if let cardsHeight {
            return min(580, headerHeight + cardsHeight)
        }
        // Used only until the first layout reports the real height.
        let estimatedCardsHeight = appState.nodes.reduce(CGFloat(0)) { acc, node in
            let hasMetrics = appState.runtimeStates[node.id]?.effectiveSummary != nil
            return acc + (hasMetrics ? 132 : 104)
        }
        return min(580, headerHeight + estimatedCardsHeight + 12)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if let nodeID = appState.selectedNodeID,
                   let node = appState.nodes.first(where: { $0.id == nodeID }) {
                    NodeDetailView(
                        appState: appState,
                        node: node,
                        onBack: {
                            withAnimation(.snappy(duration: 0.24)) {
                                appState.selectedNodeID = nil
                            }
                        },
                        onEdit: {
                            editingNode = node
                        }
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    nodeListScreen
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: appState.selectedNodeID)

            if let toast = appState.toastMessage {
                HStack(spacing: 6) {
                    Image(systemName: appState.toastIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(appState.toastIsError ? .orange : .green)
                    Text(toast)
                        .font(.pulse(.body, weight: .medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
                // Node details have a button dock at the bottom that the toast must not cover.
                .padding(.bottom, appState.selectedNodeID == nil ? 14 : 54)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: appState.toastMessage)
        .frame(width: 416, height: popoverHeight)
        .animation(.snappy(duration: 0.24), value: popoverHeight)
        .containerShape(.rect(cornerRadius: 22))
        .environment(\.alertThresholds, AlertThresholds(
            cpu: appState.settings.cpuAlertThreshold,
            disk: appState.settings.diskAlertThreshold
        ))
        .sheet(isPresented: $showingAddSheet) {
            NodeEditorSheet(appState: appState, existingNode: nil)
        }
        .sheet(item: $editingNode) { node in
            NodeEditorSheet(appState: appState, existingNode: node)
        }
        .sheet(isPresented: $showingTailscaleImport) {
            TailscaleImportSheet(appState: appState)
        }
        .sheet(isPresented: $showingAgentInstaller) {
            AgentInstallSheet()
        }
        .nodeDeletionAlert(node: $deletingNode) { appState.deleteNode(id: $0.id) }
    }

    private var nodeListScreen: some View {
        Group {
            if appState.nodes.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(appState.nodes) { node in
                            NodeCardView(
                                node: node,
                                state: appState.runtimeStates[node.id] ?? NodeRuntimeState(),
                                terminalName: appState.activeTerminal.title,
                                onSelect: {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        appState.selectedNodeID = node.id
                                    }
                                },
                                onSSH: { appState.openSSH(for: node) },
                                onCopyIP: { appState.copyAddress(for: node) },
                                onTogglePin: { appState.togglePin(nodeID: node.id) },
                                onEdit: { editingNode = node },
                                onDelete: { deletingNode = node }
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 14)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { cardsHeight = $0 }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollEdgeEffectStyle(.soft, for: .all)
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            floatingHeaderBar
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
        }
    }

    private var floatingHeaderBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(nsImage: NodePulseMark.templateImage)
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)
                Text("NodePulse")
                    .font(.pulse(.title, weight: .semibold, design: .rounded))
            }
            // Bare text in a top bar makes the system draw a hard scroll edge, even with the soft style.
            .glassEffect(.identity)

            if !appState.enabledNodes.isEmpty {
                let allOnline = appState.onlineCount == appState.enabledNodes.count
                let tint: Color = allOnline ? .green : .orange
                HStack(spacing: 5) {
                    Circle()
                        .fill(tint)
                        .frame(width: 6.5, height: 6.5)
                    Text("\(appState.onlineCount)/\(appState.enabledNodes.count) 在线")
                        .font(.pulse(.caption, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .glassEffect(.regular.tint(tint.opacity(0.24)), in: .capsule)
            }

            Spacer()

            GlassEffectContainer(spacing: 6) {
                HStack(spacing: 6) {
                    Button {
                        appState.refreshAllNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .symbolEffect(.rotate, options: .repeating, isActive: appState.isRefreshing)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(appState.isRefreshing || appState.enabledNodes.isEmpty)
                    .help("立即刷新全部节点 (⌘R)")

                    Menu {
                        Button("从 Tailscale 导入节点…", systemImage: "point.3.connected.trianglepath.dotted") {
                            showingTailscaleImport = true
                        }
                        Button("手动添加节点…", systemImage: "plus.circle") {
                            showingAddSheet = true
                        }
                        Divider()
                        Button("生成远端 Agent 安装命令…", systemImage: "terminal") {
                            showingAgentInstaller = true
                        }
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12.5, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("添加或导入远端节点")

                    Menu {
                        Button("检查更新…", systemImage: "arrow.triangle.2.circlepath") {
                            appState.updates.checkForUpdates()
                        }
                        .disabled(!appState.updates.isAvailable || !appState.updates.canCheckForUpdates)
                        Divider()
                        Button("设置…", systemImage: "gearshape") {
                            NSApp.activate(ignoringOtherApps: true)
                            openSettings()
                        }
                        .keyboardShortcut(",", modifiers: .command)
                        Divider()
                        Button("退出 NodePulse", systemImage: "power") {
                            NSApplication.shared.terminate(nil)
                        }
                        .keyboardShortcut("q", modifiers: .command)
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("设置与退出")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("尚未添加远端机器", systemImage: "server.rack")
        } description: {
            if let file = appState.invalidNodesFile {
                Text("节点配置无法读取，原文件已保留为 \(file.lastPathComponent)")
                    .help(file.path)
            } else {
                Text("在远端机器部署 Rust pulse-agent 后，可自动从本机 Tailscale 导入，或通过直连 / SSH 隧道接入。")
            }
        } actions: {
            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button {
                        showingTailscaleImport = true
                    } label: {
                        Label("从 Tailscale 导入", systemImage: "point.3.connected.trianglepath.dotted")
                    }
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)

                    Button("手动添加") {
                        showingAddSheet = true
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                }
            }

            Button("生成远端 Agent 安装命令…") {
                showingAgentInstaller = true
            }
            .buttonStyle(.link)
            .font(.pulse(.caption))
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
