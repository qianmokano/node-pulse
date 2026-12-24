import NodePulseCore
import SwiftUI

struct TailscaleImportSheet: View {
    let appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var peers: [TailscalePeer] = []
    @State private var selectedIDs: Set<String> = []
    @State private var sharedToken: String = ""
    @State private var portText: String = "9199"
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var importError: String?

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                    Text("正在探测本机 Tailscale 节点…")
                        .font(.pulse(.caption))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("无法读取 Tailscale", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { loadPeers() }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(peers) { peer in
                            let isAdded = isAlreadyAdded(peer)
                            let isSelected = selectedIDs.contains(peer.id) && !isAdded
                            HStack(spacing: 10) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 16))
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)

                                StatusDotView(isOnline: peer.online, isConnecting: false)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(peer.hostName)
                                            .font(.pulse(.title, weight: .semibold, design: .rounded))
                                        if peer.isSelf {
                                            PulseTagPill(text: String(localized: "本机"), tint: .accentColor)
                                        }
                                        PulseTagPill(text: peer.os, tint: .secondary)
                                        if isAdded {
                                            PulseTagPill(text: String(localized: "已添加"), tint: .green)
                                        }
                                    }
                                    Text(peer.preferredAddress)
                                        .font(.pulse(.caption))
                                        .foregroundStyle(.secondary)
                                }

                                Spacer()

                                if let relay = peer.relay {
                                    PulseTagPill(text: "DERP:\(relay)", tint: .secondary)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .pulseCardSurface(isHovered: isSelected, cornerMinimum: 13)
                            .contentShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(13)), isUniform: true))
                            .opacity(isAdded ? 0.55 : 1)
                            .onTapGesture {
                                guard !isAdded else { return }
                                if isSelected { selectedIDs.remove(peer.id) }
                                else { selectedIDs.insert(peer.id) }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }
                .scrollEdgeEffectStyle(.soft, for: .all)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("从 Tailscale 导入节点")
                        .font(.headline)
                    Text("自动读取本机 tailscale status --json 节点列表")
                        .font(.pulse(.caption))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    loadPeers()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .disabled(isLoading)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 10) {
                if !isLoading && errorMessage == nil {
                    HStack(spacing: 8) {
                        SecureField("预设 Agent Token（可选，后续可逐台编辑）", text: $sharedToken)
                            .textFieldStyle(.roundedBorder)
                        TextField("端口", text: $portText)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 68)
                    }
                }

                if NodeConfig.parsePort(portText) == nil {
                    SettingsErrorLabel(message: String(localized: "端口必须是 1 到 65535 之间的数字"))
                }

                if let importError {
                    Label(importError, systemImage: "exclamationmark.triangle.fill")
                        .font(.pulse(.body, weight: .medium))
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                GlassEffectContainer(spacing: 8) {
                    HStack {
                        Button("取消") { dismiss() }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                            .keyboardShortcut(.cancelAction)
                        Spacer()
                        Button("导入选中 (\(selectedIDs.count))") {
                            importSelected()
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .disabled(selectedIDs.isEmpty || NodeConfig.parsePort(portText) == nil)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 500, height: 470)
        .onAppear { loadPeers() }
    }

    private func isAlreadyAdded(_ peer: TailscalePeer) -> Bool {
        appState.nodes.contains { peer.isTarget(of: $0.connection) }
    }

    private func loadPeers() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                peers = try await TailscaleDiscovery.discoverPeers()
                isLoading = false
            } catch {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func importSelected() {
        guard let port = NodeConfig.parsePort(portText) else { return }
        let token = sharedToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let count = selectedIDs.count
        importError = nil
        for peer in peers where selectedIDs.contains(peer.id) {
            let node = NodeConfig(
                name: peer.hostName,
                connection: .tailscale(host: peer.preferredAddress, port: port),
                sshTarget: peer.preferredAddress
            )
            do {
                try appState.upsertNode(node, token: token.isEmpty ? nil : token)
                // Trying again after an error must not import this one twice.
                selectedIDs.remove(peer.id)
            } catch {
                importError = String(localized: "导入 \(peer.hostName) 失败：\(error.localizedDescription)")
                return
            }
        }
        appState.showToast(String(localized: "已导入 \(count) 个 Tailscale 节点"))
        dismiss()
    }
}
