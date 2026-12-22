import AppKit
import NodePulseCore
import SwiftUI

struct PopoverRootView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @State private var showingAddSheet = false
    @State private var showingTailscaleImport = false
    @State private var showingAgentInstaller = false

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                if let nodeID = appState.selectedNodeID,
                   let node = appState.nodes.first(where: { $0.id == nodeID }) {
                    NodeDetailView(
                        appState: appState,
                        node: node,
                        onBack: { appState.selectedNodeID = nil }
                    )
                } else {
                    headerBar
                    Divider()
                    nodeListContent
                    Divider()
                    footerBar
                }
            }

            if let toast = appState.toastMessage {
                Text(toast)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.ultraThickMaterial, in: Capsule())
                    .shadow(radius: 4)
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: appState.toastMessage)
        .frame(width: 404, height: 580)
        .sheet(isPresented: $showingAddSheet) {
            NodeEditorSheet(appState: appState, existingNode: nil)
        }
        .sheet(isPresented: $showingTailscaleImport) {
            TailscaleImportSheet(appState: appState)
        }
        .sheet(isPresented: $showingAgentInstaller) {
            AgentInstallSheet()
        }
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "server.rack")
                    .font(.system(size: 13, weight: .semibold))
                Text("NodePulse")
                    .font(.system(size: 13, weight: .semibold))
            }

            if !appState.enabledNodes.isEmpty {
                Text("\(appState.onlineCount)/\(appState.enabledNodes.count) 在线")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (appState.onlineCount == appState.enabledNodes.count ? Color.green : Color.orange)
                            .opacity(0.15),
                        in: Capsule()
                    )
                    .foregroundStyle(appState.onlineCount == appState.enabledNodes.count ? .green : .orange)
            }

            Spacer()

            Button {
                appState.refreshAllNow()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("立即刷新全部节点")

            Menu {
                Button("从 Tailscale 导入节点…") {
                    showingTailscaleImport = true
                }
                Button("手动添加节点…") {
                    showingAddSheet = true
                }
                Divider()
                Button("生成远端 Agent 安装命令…") {
                    showingAgentInstaller = true
                }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("添加或导入远端节点")

            Button {
                NSApp.activate(ignoringOtherApps: true)
                openSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
            }
            .buttonStyle(.borderless)
            .help("打开设置")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var nodeListContent: some View {
        if appState.nodes.isEmpty {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "network")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("尚未添加远端机器")
                    .font(.headline)
                Text("在远端机器部署 Rust pulse-agent 后，可自动从本机 Tailscale 导入，或通过直连 / SSH 隧道接入。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)

                HStack(spacing: 10) {
                    Button("从 Tailscale 导入") {
                        showingTailscaleImport = true
                    }
                    .buttonStyle(.borderedProminent)

                    Button("手动添加") {
                        showingAddSheet = true
                    }
                    .buttonStyle(.bordered)
                }

                Button("生成远端 Agent 安装命令") {
                    showingAgentInstaller = true
                }
                .buttonStyle(.link)
                .font(.caption)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(appState.nodes) { node in
                        NodeCardView(
                            node: node,
                            state: appState.runtimeStates[node.id] ?? NodeRuntimeState(),
                            terminalName: appState.settings.terminalApp.rawValue,
                            onSelect: { appState.selectedNodeID = node.id },
                            onSSH: { appState.openSSH(for: node) },
                            onCopyIP: { appState.copyAddress(for: node) },
                            onTogglePin: { appState.togglePin(nodeID: node.id) }
                        )
                    }
                }
                .padding(12)
            }
        }
    }

    private var footerBar: some View {
        HStack {
            Text("默认终端：\(appState.settings.terminalApp.rawValue)")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Spacer()
            Button("退出") {
                NSApplication.shared.terminate(nil)
            }
            .buttonStyle(.borderless)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}
