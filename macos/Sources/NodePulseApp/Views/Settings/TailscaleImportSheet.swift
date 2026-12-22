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

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("从 Tailscale 导入节点")
                        .font(.headline)
                    Text("自动读取本机 tailscale status --json 节点列表")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("刷新") { loadPeers() }
                    .disabled(isLoading)
            }
            .padding(14)

            Divider()

            if isLoading {
                VStack(spacing: 8) {
                    Spacer()
                    ProgressView()
                    Text("正在探测 Tailscale 节点…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            } else if let errorMessage {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Spacer()
                }
            } else {
                List(peers) { peer in
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: { selectedIDs.contains(peer.id) },
                            set: { checked in
                                if checked { selectedIDs.insert(peer.id) }
                                else { selectedIDs.remove(peer.id) }
                            }
                        ))
                        .labelsHidden()

                        Circle()
                            .fill(peer.online ? Color.green : Color.secondary.opacity(0.4))
                            .frame(width: 8, height: 8)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(peer.hostName)
                                    .font(.subheadline.weight(.semibold))
                                if peer.isSelf {
                                    Text("本机")
                                        .font(.caption2)
                                        .padding(.horizontal, 4)
                                        .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                                }
                                Text(peer.os)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Text(peer.preferredAddress)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let relay = peer.relay {
                            Text("DERP:\(relay)")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }

                Divider()

                Form {
                    HStack {
                        SecureField("预设 Agent Token（可选，后续也可逐台修改）", text: $sharedToken)
                        TextField("端口", text: $portText)
                            .frame(width: 72)
                    }
                }
                .formStyle(.grouped)
                .frame(height: 68)
            }

            Divider()

            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("导入选中 (\(selectedIDs.count))") {
                    importSelected()
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedIDs.isEmpty)
            }
            .padding(12)
        }
        .frame(width: 480, height: 440)
        .onAppear { loadPeers() }
    }

    private func loadPeers() {
        isLoading = true
        errorMessage = nil
        Task {
            do {
                let discovered = try await TailscaleDiscovery.discoverPeers()
                peers = discovered
                isLoading = false
            } catch {
                errorMessage = error.localizedDescription
                isLoading = false
            }
        }
    }

    private func importSelected() {
        let port = Int(portText) ?? 9199
        for peer in peers where selectedIDs.contains(peer.id) {
            let node = NodeConfig(
                name: peer.hostName,
                connection: .tailscale(host: peer.preferredAddress, port: port),
                sshTarget: peer.preferredAddress
            )
            appState.upsertNode(node, token: sharedToken.isEmpty ? nil : sharedToken)
        }
        appState.showToast("已导入 \(selectedIDs.count) 个 Tailscale 节点")
        dismiss()
    }
}
