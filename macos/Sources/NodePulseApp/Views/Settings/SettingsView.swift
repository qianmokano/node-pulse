import NodePulseCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var editingNode: NodeConfig?
    @State private var showingNewNode = false
    @State private var showingTailscaleImport = false
    @State private var showingAgentInstaller = false

    var body: some View {
        TabView {
            nodesTab
                .tabItem { Label("节点管理", systemImage: "server.rack") }
            generalTab
                .tabItem { Label("通用与告警", systemImage: "slider.horizontal.3") }
        }
        .frame(width: 540, height: 420)
        .sheet(isPresented: $showingNewNode) {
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

    private var nodesTab: some View {
        VStack(spacing: 0) {
            List {
                ForEach(appState.nodes) { node in
                    HStack(spacing: 10) {
                        StatusDotView(
                            isOnline: appState.runtimeStates[node.id]?.status.isOnline == true,
                            isConnecting: appState.runtimeStates[node.id]?.status == .connecting
                        )
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(node.name)
                                    .font(.headline)
                                Text(node.connection.badgeLabel)
                                    .font(.caption2)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                if node.isPinnedInMenuBar {
                                    Image(systemName: "pin.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                            Text(node.connection.displayAddress)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("编辑") {
                            editingNode = node
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Button(role: .destructive) {
                            appState.deleteNode(id: node.id)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 3)
                }
            }

            Divider()

            HStack {
                Button("从 Tailscale 导入…") {
                    showingTailscaleImport = true
                }
                Button("手动添加节点…") {
                    showingNewNode = true
                }
                Spacer()
                Button("生成 Agent 安装命令…") {
                    showingAgentInstaller = true
                }
            }
            .padding(12)
        }
    }

    private var generalTab: some View {
        Form {
            Section("状态栏与终端") {
                Picker("状态栏展示模式", selection: Binding(
                    get: { appState.settings.menuBarDisplayMode },
                    set: { val in appState.updateSettings { $0.menuBarDisplayMode = val } }
                )) {
                    ForEach(MenuBarDisplayMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                Picker("一键 SSH 默认终端", selection: Binding(
                    get: { appState.settings.terminalApp },
                    set: { val in appState.updateSettings { $0.terminalApp = val } }
                )) {
                    ForEach(TerminalApp.allCases) { term in
                        Text(term.rawValue).tag(term)
                    }
                }

                Toggle("登录 macOS 时自动启动", isOn: Binding(
                    get: { appState.settings.launchAtLogin },
                    set: { val in appState.updateSettings { $0.launchAtLogin = val } }
                ))
            }

            Section("刷新与省电") {
                Stepper(
                    "实时流刷新间隔：\(appState.settings.activeStreamSeconds) 秒",
                    value: Binding(
                        get: { appState.settings.activeStreamSeconds },
                        set: { val in appState.updateSettings { $0.activeStreamSeconds = val } }
                    ),
                    in: 1...10
                )
                Stepper(
                    "后台摘要轮询：\(Int(appState.settings.backgroundPollSeconds)) 秒",
                    value: Binding(
                        get: { Int(appState.settings.backgroundPollSeconds) },
                        set: { val in appState.updateSettings { $0.backgroundPollSeconds = Double(val) } }
                    ),
                    in: 5...120,
                    step: 5
                )
            }

            Section("本地告警通知") {
                Toggle("启用离线与高负载系统通知", isOn: Binding(
                    get: { appState.settings.alertsEnabled },
                    set: { val in appState.updateSettings { $0.alertsEnabled = val } }
                ))
                Stepper(
                    "CPU 告警阈值：\(Int(appState.settings.cpuAlertThreshold))%",
                    value: Binding(
                        get: { Int(appState.settings.cpuAlertThreshold) },
                        set: { val in appState.updateSettings { $0.cpuAlertThreshold = Double(val) } }
                    ),
                    in: 50...100,
                    step: 5
                )
                Stepper(
                    "磁盘告警阈值：\(Int(appState.settings.diskAlertThreshold))%",
                    value: Binding(
                        get: { Int(appState.settings.diskAlertThreshold) },
                        set: { val in appState.updateSettings { $0.diskAlertThreshold = Double(val) } }
                    ),
                    in: 50...100,
                    step: 5
                )
            }
        }
        .formStyle(.grouped)
        .padding(8)
    }
}
