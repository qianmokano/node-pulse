import NodePulseCore
import SwiftUI

enum DetailTab: String, CaseIterable, Identifiable {
    case overview = "概览"
    case gpuThermal = "GPU/功耗"
    case docker = "Docker"
    case processes = "进程"

    var id: String { rawValue }
}

struct NodeDetailView: View {
    let appState: AppState
    let node: NodeConfig
    let onBack: () -> Void
    @State private var selectedTab: DetailTab = .overview

    private var state: NodeRuntimeState {
        appState.runtimeStates[node.id] ?? NodeRuntimeState()
    }

    var body: some View {
        VStack(spacing: 0) {
            detailHeader
            Divider()
            Picker("", selection: $selectedTab) {
                ForEach(DetailTab.allCases) { tab in
                    Text(tabLabel(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if let snapshot = state.snapshot {
                ScrollView {
                    Group {
                        switch selectedTab {
                        case .overview:
                            OverviewTabView(snapshot: snapshot, history: state.history)
                        case .gpuThermal:
                            GPUThermalTabView(snapshot: snapshot, history: state.history)
                        case .docker:
                            DockerTabView(docker: snapshot.docker)
                        case .processes:
                            ProcessesTabView(processes: snapshot.topProcesses)
                        }
                    }
                    .padding(12)
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    if case .offline(let reason) = state.status {
                        Image(systemName: "wifi.slash")
                            .font(.largeTitle)
                            .foregroundStyle(.red)
                        Text("节点离线")
                            .font(.headline)
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                    } else {
                        ProgressView()
                        Text("正在加载实时遥测快照…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            quickActionsBar
        }
    }

    private var detailHeader: some View {
        HStack(spacing: 8) {
            Button(action: onBack) {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                    Text("返回")
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.borderless)

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    StatusDotView(isOnline: state.status.isOnline, isConnecting: state.status == .connecting)
                    Text(node.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                Text(node.connection.displayAddress)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if let rtt = state.rttMs, state.status.isOnline {
                Text("\(rtt) ms")
                    .font(.system(size: 10, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var quickActionsBar: some View {
        HStack(spacing: 8) {
            Button {
                appState.openSSH(for: node)
            } label: {
                Label("SSH (\(appState.settings.terminalApp.rawValue))", systemImage: "terminal")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                appState.copyAddress(for: node)
            } label: {
                Label("复制地址", systemImage: "doc.on.doc")
                    .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                appState.copySSHCommand(for: node)
            } label: {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 11))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("复制 SSH 命令")

            if let customURL = node.customURL, !customURL.isEmpty {
                Button {
                    QuickActionRunner.openURL(customURL)
                } label: {
                    Image(systemName: "safari")
                        .font(.system(size: 11))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("打开自定义链接：\(customURL)")
            }

            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func tabLabel(_ tab: DetailTab) -> String {
        if tab == .docker, let docker = state.snapshot?.docker, docker.available {
            return "Docker (\(docker.runningCount))"
        }
        return tab.rawValue
    }
}
