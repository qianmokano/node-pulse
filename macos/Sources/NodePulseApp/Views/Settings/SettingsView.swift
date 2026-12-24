import AppKit
import NodePulseCore
import SwiftUI

struct SettingsView: View {
    @Bindable var appState: AppState
    @State private var editingNode: NodeConfig?
    @State private var deletingNode: NodeConfig?
    @State private var showingNewNode = false
    @State private var showingTailscaleImport = false
    @State private var showingAgentInstaller = false

    var body: some View {
        TabView {
            Tab("节点管理", systemImage: "server.rack") {
                nodesTab
            }
            Tab("通用与告警", systemImage: "slider.horizontal.3") {
                generalTab
            }
            Tab("关于", systemImage: "info.circle") {
                aboutTab
            }
        }
        .frame(width: 560, height: 440)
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
        .nodeDeletionAlert(node: $deletingNode) { appState.deleteNode(id: $0.id) }
        .onAppear { syncWithSystemSettings() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            syncWithSystemSettings()
        }
    }

    private var nodesTab: some View {
        Group {
            if appState.nodes.isEmpty {
                ContentUnavailableView {
                    Label("暂无监控节点", systemImage: "server.rack")
                } description: {
                    Text("从 Tailscale 一键导入，或手动添加直连 / SSH 隧道节点。")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(appState.nodes) { node in
                            HStack(spacing: 10) {
                                StatusDotView(
                                    isOnline: appState.runtimeStates[node.id]?.status.isOnline == true,
                                    isConnecting: appState.runtimeStates[node.id]?.status == .connecting
                                )
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(node.name)
                                            .font(.pulse(.title, weight: .semibold, design: .rounded))
                                        PulseTagPill(text: node.connection.badgeLabel, tint: .secondary)
                                        if node.isPinnedInMenuBar {
                                            Image(systemName: "pin.fill")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Text(node.connection.displayAddress)
                                        .font(.pulse(.caption))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                GlassEffectContainer(spacing: 6) {
                                    HStack(spacing: 6) {
                                        Button("编辑") {
                                            editingNode = node
                                        }
                                        .buttonStyle(.glass)
                                        .buttonBorderShape(.capsule)
                                        .controlSize(.small)

                                        Button(role: .destructive) {
                                            deletingNode = node
                                        } label: {
                                            Image(systemName: "trash")
                                                .frame(width: 22, height: 22)
                                        }
                                        .buttonStyle(.glass)
                                        .buttonBorderShape(.circle)
                                        .controlSize(.small)
                                    }
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .pulseCardSurface(cornerMinimum: 13)
                        }
                    }
                    .padding(14)
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                if let error = appState.saveError {
                    SettingsErrorLabel(message: error)
                }
                nodeActions
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private var nodeActions: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    showingTailscaleImport = true
                } label: {
                    Label("从 Tailscale 导入", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)

                Button {
                    showingNewNode = true
                } label: {
                    Label("手动添加", systemImage: "plus")
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)

                Spacer()

                Button {
                    showingAgentInstaller = true
                } label: {
                    Label("安装命令", systemImage: "terminal")
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
            }
        }
    }

    private var generalTab: some View {
        Form {
            if let error = appState.saveError {
                SettingsErrorLabel(message: error)
            }
            if appState.language.isAvailable {
                languageSection
            }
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
                        Text(term == .system ? String(localized: "\(term.title)（\(QuickActionRunner.resolveTerminal(.system).title)）") : term.title)
                            .tag(term)
                    }
                }

                Toggle("登录 macOS 时自动启动", isOn: Binding(
                    get: { appState.settings.launchAtLogin },
                    set: { appState.setLaunchAtLogin($0) }
                ))
                if let message = appState.loginItemMessage {
                    SettingsErrorLabel(message: message)
                }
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
        .scrollEdgeEffectStyle(.soft, for: .all)
    }

    private func syncWithSystemSettings() {
        appState.syncLaunchAtLogin()
        appState.language.sync()
    }

    private var languageSection: some View {
        Section("语言") {
            Picker("显示语言", selection: Binding(
                get: { appState.language.selected },
                set: { appState.language.select($0) }
            )) {
                Text("跟随系统默认").tag(String?.none)
                Divider()
                ForEach(LanguageController.supported, id: \.self) { language in
                    Text(verbatim: LanguageController.name(of: language)).tag(String?.some(language))
                }
            }
            if appState.language.needsRestart {
                LabeledContent("重新启动 NodePulse 后生效") {
                    Button("立即重新启动") { appState.language.restart() }
                }
            }
        }
    }

    private var aboutTab: some View {
        Form {
            Section("版本") {
                LabeledContent("当前版本", value: appState.updates.currentVersion)
            }

            Section("更新") {
                if appState.updates.isAvailable {
                    Toggle("自动检查更新", isOn: Binding(
                        get: { appState.updates.automaticallyChecksForUpdates },
                        set: { appState.updates.setAutomaticallyChecksForUpdates($0) }
                    ))
                    Toggle("自动下载并安装更新", isOn: Binding(
                        get: { appState.updates.automaticallyDownloadsUpdates },
                        set: { appState.updates.setAutomaticallyDownloadsUpdates($0) }
                    ))
                    .disabled(
                        !appState.updates.automaticallyChecksForUpdates
                            || !appState.updates.allowsAutomaticUpdates
                    )

                    HStack(spacing: 10) {
                        Button {
                            appState.updates.checkForUpdates()
                        } label: {
                            Label("检查更新…", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(!appState.updates.canCheckForUpdates)

                        Spacer()

                        Text("由 Sparkle 提供")
                            .font(.pulse(.caption))
                            .foregroundStyle(.secondary)
                    }
                } else if let message = appState.updates.unavailableMessage {
                    SettingsErrorLabel(message: message)
                    Text("更新功能仅在打包并配置 Sparkle 更新源与签名公钥的 App 中可用。")
                        .font(.pulse(.body))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
    }
}

struct SettingsErrorLabel: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.pulse(.body, weight: .medium))
            .foregroundStyle(.red)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
