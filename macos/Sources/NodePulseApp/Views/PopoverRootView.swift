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
    @State private var refreshTrigger = 0

    private var popoverHeight: CGFloat {
        if appState.selectedNodeID != nil {
            return 580
        }
        if appState.nodes.isEmpty {
            return 340
        }
        let estimatedCardsHeight = appState.nodes.reduce(CGFloat(0)) { acc, node in
            let hasMetrics = appState.runtimeStates[node.id]?.effectiveSummary != nil
            return acc + (hasMetrics ? 132 : 104)
        }
        let chromeAndPadding: CGFloat = 122
        return min(580, max(240, estimatedCardsHeight + chromeAndPadding))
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
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(toast)
                        .font(.system(size: 11.5, weight: .medium))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.bottom, 54)
                .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.22), value: appState.toastMessage)
        .frame(width: 416, height: popoverHeight)
        .animation(.snappy(duration: 0.24), value: popoverHeight)
        .containerShape(.rect(cornerRadius: 22))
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
    }

    private var nodeListScreen: some View {
        Group {
            if appState.nodes.isEmpty {
                emptyStateView
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(appState.nodes) { node in
                            NodeCardView(
                                node: node,
                                state: appState.runtimeStates[node.id] ?? NodeRuntimeState(),
                                terminalName: appState.settings.terminalApp.rawValue,
                                onSelect: {
                                    withAnimation(.snappy(duration: 0.24)) {
                                        appState.selectedNodeID = node.id
                                    }
                                },
                                onSSH: { appState.openSSH(for: node) },
                                onCopyIP: { appState.copyAddress(for: node) },
                                onTogglePin: { appState.togglePin(nodeID: node.id) },
                                onEdit: { editingNode = node },
                                onDelete: { appState.deleteNode(id: node.id) }
                            )
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            floatingHeaderBar
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            floatingFooterBar
        }
    }

    private var floatingHeaderBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "server.rack")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("NodePulse")
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
            }

            if !appState.enabledNodes.isEmpty {
                let allOnline = appState.onlineCount == appState.enabledNodes.count
                let tint: Color = allOnline ? .green : .orange
                HStack(spacing: 5) {
                    Circle()
                        .fill(tint)
                        .frame(width: 6.5, height: 6.5)
                    Text("\(appState.onlineCount)/\(appState.enabledNodes.count) 在线")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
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
                        refreshTrigger += 1
                        appState.refreshAllNow()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .semibold))
                            .symbolEffect(.bounce, value: refreshTrigger)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .keyboardShortcut("r", modifiers: .command)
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
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("添加或导入远端节点")

                    Button {
                        NSApp.activate(ignoringOtherApps: true)
                        openSettings()
                    } label: {
                        Image(systemName: "gearshape")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .circle)
                    .help("打开设置 (⌘,)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    private var floatingFooterBar: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: "terminal")
                        .font(.system(size: 10.5, weight: .medium))
                    Text(appState.settings.terminalApp.rawValue)
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(.primary.opacity(0.8))
                .padding(.horizontal, 11)
                .frame(height: 26)
                .glassEffect(.regular, in: .capsule)

                Spacer()

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Text("退出")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 26)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label("尚未添加远端机器", systemImage: "server.rack")
        } description: {
            Text("在远端机器部署 Rust pulse-agent 后，可自动从本机 Tailscale 导入，或通过直连 / SSH 隧道接入。")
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
            .font(.caption)
            .padding(.top, 4)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
