import NodePulseCore
import SwiftUI

enum DetailTab: CaseIterable, Identifiable {
    case overview
    case gpuThermal
    case docker
    case processes

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: return String(localized: "概览")
        case .gpuThermal: return "GPU"
        case .docker: return "Docker"
        case .processes: return String(localized: "进程")
        }
    }

    var symbolName: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .gpuThermal: return "flame"
        case .docker: return "shippingbox"
        case .processes: return "list.bullet.rectangle"
        }
    }
}

struct NodeDetailView: View {
    let appState: AppState
    let node: NodeConfig
    let onBack: () -> Void
    let onEdit: () -> Void
    @State private var selectedTab: DetailTab = .overview

    private var state: NodeRuntimeState {
        appState.runtimeStates[node.id] ?? NodeRuntimeState()
    }

    var body: some View {
        // Values also go stale while nothing arrives, so this cannot rely on state changes alone.
        TimelineView(.periodic(from: .now, by: 5)) { context in
            content(now: max(context.date, .now))
        }
    }

    private func content(now: Date) -> some View {
        Group {
            if let snapshot = state.snapshot {
                ScrollView {
                    Group {
                        switch selectedTab {
                        case .overview:
                            OverviewTabView(snapshot: snapshot, history: state.history)
                        case .gpuThermal:
                            GPUThermalTabView(snapshot: snapshot, history: state.history)
                        case .docker:
                            DockerTabView(docker: snapshot.docker, isStale: snapshot.dockerStale == true)
                        case .processes:
                            ProcessesTabView(processes: snapshot.topProcesses)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .staleData(state.offlineReason != nil || state.isSnapshotOutdated(now: now))
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
            } else {
                detailPlaceholder
            }
        }
        .safeAreaBar(edge: .top, spacing: 0) {
            floatingTopChrome(now: now)
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            floatingQuickActionsDock
        }
    }

    private func floatingTopChrome(now: Date) -> some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Button(action: onBack) {
                    Label("返回", systemImage: "chevron.left")
                        .font(.pulse(.body, weight: .semibold))
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .keyboardShortcut(.escape, modifiers: [])

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        StatusDotView(isOnline: state.status.isOnline, isConnecting: state.status == .connecting)
                        Text(node.name)
                            .font(.pulse(.title, weight: .semibold, design: .rounded))
                            .lineLimit(1)
                    }
                    Text(node.connection.displayAddress)
                        .font(.pulse(.caption))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                // Bare text in a top bar makes the system draw a hard scroll edge, even with the soft style.
                .glassEffect(.identity)

                Spacer()

                if let rtt = state.rttMs, state.status.isOnline {
                    Text("\(rtt) ms")
                        .font(.pulse(.caption, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .glassEffect(.regular, in: .capsule)
                }

                Button(action: onEdit) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 26, height: 26)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .circle)
                .help("编辑节点与 Token")
            }

            GlassSegmentedControl(
                options: DetailTab.allCases,
                selection: $selectedTab,
                label: tabLabel,
                icon: \.symbolName,
                floating: true
            )

            // Without a snapshot the placeholder already explains the problem.
            if state.snapshot != nil, let reason = state.offlineReason {
                HStack(spacing: 6) {
                    OfflineNoticeView(reason: reason, lastUpdated: state.snapshotUpdated)
                    Spacer(minLength: 4)
                    Group {
                        switch reason.kind {
                        case .token: Button("配置 Token", action: onEdit)
                        case .address: Button("修改地址", action: onEdit)
                        case .other: retryButton
                        }
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.mini)
                }
                .modifier(FloatingNoticeModifier())
            } else if state.isSnapshotOutdated(now: now), let updated = state.snapshotUpdated {
                HStack(spacing: 5) {
                    Image(systemName: "clock.arrow.circlepath")
                        .foregroundStyle(.orange)
                    Text("\(MetricFormatting.age(since: updated, now: now))更新")
                        .fontWeight(.semibold)
                    Text("正在获取最新数据…")
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .font(.pulse(.body))
                .lineLimit(1)
                .modifier(FloatingNoticeModifier())
                .accessibilityElement(children: .combine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 11)
        .padding(.bottom, 8)
    }

    private var floatingQuickActionsDock: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    appState.openSSH(for: node)
                } label: {
                    Label("SSH · \(appState.activeTerminal.title)", systemImage: "terminal")
                        .font(.pulse(.body, weight: .semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glassProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.regular)

                Button {
                    appState.copyAddress(for: node)
                } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.system(size: 11.5, weight: .semibold))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help("复制地址（\(node.connection.copyableAddress)）")

                Button {
                    appState.copySSHCommand(for: node)
                } label: {
                    Image(systemName: "chevron.left.forwardslash.chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 24)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help("复制完整 SSH 命令")

                if let customURL = node.customURL, !customURL.isEmpty {
                    Button {
                        QuickActionRunner.openURL(customURL)
                    } label: {
                        Image(systemName: "safari")
                            .font(.system(size: 11.5, weight: .semibold))
                            .frame(width: 26, height: 24)
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .help("打开自定义链接：\(customURL)")
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private var retryButton: some View {
        Button("重试") {
            appState.refreshNow(node: node)
        }
        .disabled(appState.refreshingNodeIDs.contains(node.id))
    }

    @ViewBuilder
    private var detailPlaceholder: some View {
        if case .offline(let reason) = state.status {
            ContentUnavailableView {
                Label("节点离线", systemImage: "wifi.slash")
            } description: {
                Text(reason.message)
            } actions: {
                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("配置节点 / Token", action: onEdit)
                            .buttonStyle(.glassProminent)
                            .buttonBorderShape(.capsule)
                        retryButton
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在加载实时遥测快照…")
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func tabLabel(_ tab: DetailTab) -> String {
        if tab == .docker, let snapshot = state.snapshot, snapshot.docker.available, snapshot.dockerStale != true {
            return "Docker \(snapshot.docker.runningCount)"
        }
        return tab.title
    }
}

/// Keeps a notice in the top bar readable over the content that scrolls under it.
private struct FloatingNoticeModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .glassEffect(.regular, in: .capsule)
    }
}
