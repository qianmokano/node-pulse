import NodePulseCore
import SwiftUI

struct NodeEditorSheet: View {
    enum ModeKind: CaseIterable, Identifiable {
        case tailscale
        case direct
        case sshTunnel
        var id: Self { self }

        var title: String {
            switch self {
            case .tailscale: return "Tailscale"
            case .direct: return String(localized: "直连 HTTP/S")
            case .sshTunnel: return String(localized: "SSH 隧道")
            }
        }
    }

    /// The inputs a connection test result depends on.
    private struct TestInput: Equatable {
        let connection: ConnectionMode?
        let token: String
    }

    let appState: AppState
    let existingNode: NodeConfig?
    @Environment(\.dismiss) private var dismiss

    @State private var name: String = ""
    @State private var modeKind: ModeKind = .tailscale
    @State private var tailscaleHost: String = ""
    @State private var tailscalePort: String = "9199"
    @State private var directURL: String = ""
    @State private var allowInsecureTLS: Bool = false
    @State private var sshTunnelHost: String = ""
    @State private var sshRemotePort: String = "9199"
    @State private var customURL: String = ""
    @State private var token: String = ""
    @State private var storedToken: String = ""
    @State private var isPinned: Bool = false
    @State private var testStatus: String?
    @State private var isTestSuccessful = false
    @State private var isTesting = false
    @State private var testStatusHeight: CGFloat = 0

    var body: some View {
        Form {
            Section("基本信息") {
                TextField("显示名称（如 mac-mini / vps-sg）", text: $name)
                GlassSegmentedControl(
                    options: ModeKind.allCases,
                    selection: $modeKind,
                    label: \.title
                )
            }

            Section("连接参数") {
                switch modeKind {
                case .tailscale:
                    TextField("Tailscale IP 或 MagicDNS", text: $tailscaleHost)
                    TextField("Agent 端口", text: $tailscalePort)
                    portErrorLabel(tailscalePort)
                    addressErrorLabel(tailscaleHost)
                case .direct:
                    TextField("URL（如 http://192.168.1.10:9199）", text: $directURL)
                    Toggle("允许自签名 HTTPS 证书", isOn: $allowInsecureTLS)
                    addressErrorLabel(directURL)
                case .sshTunnel:
                    TextField("SSH 主机（支持 ~/.ssh/config 别名，如 mini）", text: $sshTunnelHost)
                    TextField("远端 Agent 本地端口", text: $sshRemotePort)
                    portErrorLabel(sshRemotePort)
                    addressErrorLabel(sshTunnelHost)
                }

                HStack {
                    SecureField("Bearer Token（存入 macOS Keychain）", text: $token)
                    Button("生成") {
                        token = QuickActionRunner.generateSecureToken()
                    }
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                }
            }

            Section("快捷操作") {
                TextField("自定义快捷链接", text: $customURL, prompt: Text(verbatim: String(localized: "可选，例如 https://panel.example.com")))
                if !hasValidCustomURL {
                    SettingsErrorLabel(message: String(localized: "地址格式无效"))
                }
                Toggle("在状态栏摘要模式中置顶此主机", isOn: $isPinned)
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                if let testStatus {
                    HStack(spacing: 6) {
                        Image(systemName: isTestSuccessful ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(isTestSuccessful ? .green : .red)
                        // Grows with the message, then scrolls: ssh errors can span many lines.
                        ScrollView {
                            Text(testStatus)
                                .font(.pulse(.body, weight: .medium))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                                    testStatusHeight = $0
                                }
                        }
                        .frame(height: min(testStatusHeight, 110))
                        .scrollBounceBehavior(.basedOnSize)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassEffect(
                        .regular.tint((isTestSuccessful ? Color.green : Color.red).opacity(0.16)),
                        in: ConcentricRectangle(corners: .concentric(minimum: .fixed(12)), isUniform: true)
                    )
                }

                GlassEffectContainer(spacing: 8) {
                    HStack(spacing: 8) {
                        Button("取消") { dismiss() }
                            .buttonStyle(.glass)
                            .buttonBorderShape(.capsule)
                            .keyboardShortcut(.cancelAction)

                        Spacer()

                        Button(isTesting ? "测试中…" : "测试连接") {
                            runTest()
                        }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .disabled(isTesting || cleanToken.isEmpty || !hasValidConnection)

                        Button("保存") {
                            save()
                        }
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                        .keyboardShortcut(.defaultAction)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !hasValidConnection || !hasValidCustomURL)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .frame(width: 480, height: 560)
        .onAppear { populateInitialValues() }
        .onChange(of: testInput) { testStatus = nil }
    }

    private var testInput: TestInput {
        TestInput(connection: buildNodeConfig()?.connection, token: cleanToken)
    }

    /// Pasted tokens often come with a space or line break.
    private var cleanToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private func portErrorLabel(_ text: String) -> some View {
        if NodeConfig.parsePort(text) == nil {
            SettingsErrorLabel(message: String(localized: "端口必须是 1 到 65535 之间的数字"))
        }
    }

    private var hasValidConnection: Bool {
        buildNodeConfig()?.connection.hasValidAddress == true
    }

    private var cleanCustomURL: String {
        customURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasValidCustomURL: Bool {
        cleanCustomURL.isEmpty || QuickActionRunner.webURL(cleanCustomURL) != nil
    }

    /// An empty address needs no message, it is just not filled in yet.
    @ViewBuilder
    private func addressErrorLabel(_ text: String) -> some View {
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let connection = buildNodeConfig()?.connection, !connection.hasValidAddress {
            SettingsErrorLabel(message: String(localized: "地址格式无效"))
        }
    }

    private func populateInitialValues() {
        guard let node = existingNode else { return }
        name = node.name
        customURL = node.customURL ?? ""
        isPinned = node.isPinnedInMenuBar
        token = appState.token(for: node.id)
        storedToken = token

        switch node.connection {
        case .tailscale(let host, let port):
            modeKind = .tailscale
            tailscaleHost = host
            tailscalePort = "\(port)"
        case .direct(let url, let allow):
            modeKind = .direct
            directURL = url
            allowInsecureTLS = allow
        case .sshTunnel(let host, let port):
            modeKind = .sshTunnel
            sshTunnelHost = host
            sshRemotePort = "\(port)"
        }
    }

    /// Nil while the port is invalid.
    private func buildNodeConfig() -> NodeConfig? {
        let connection: ConnectionMode
        switch modeKind {
        case .tailscale:
            guard let port = NodeConfig.parsePort(tailscalePort) else { return nil }
            connection = .tailscale(
                host: tailscaleHost.trimmingCharacters(in: .whitespacesAndNewlines),
                port: port
            )
        case .direct:
            connection = .direct(
                baseURL: directURL.trimmingCharacters(in: .whitespacesAndNewlines),
                allowInsecureTLS: allowInsecureTLS
            )
        case .sshTunnel:
            guard let port = NodeConfig.parsePort(sshRemotePort) else { return nil }
            connection = .sshTunnel(
                sshHost: sshTunnelHost.trimmingCharacters(in: .whitespacesAndNewlines),
                remotePort: port
            )
        }

        return NodeConfig(
            id: existingNode?.id ?? UUID(),
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            connection: connection,
            customURL: QuickActionRunner.webURL(cleanCustomURL)?.absoluteString,
            isPinnedInMenuBar: isPinned,
            isEnabled: true
        )
    }

    private func runTest() {
        guard let candidate = buildNodeConfig() else { return }
        isTesting = true
        testStatus = nil
        let input = testInput
        Task {
            let result = await appState.testConnection(node: candidate, token: input.token)
            isTesting = false
            // Parameters were edited while testing, so this result no longer applies.
            guard input == testInput else { return }
            switch result {
            case .success(let msg):
                isTestSuccessful = true
                testStatus = msg
            case .failure(let err):
                isTestSuccessful = false
                testStatus = String(localized: "连接失败：\(err.localizedDescription)")
            }
        }
    }

    private func save() {
        guard let node = buildNodeConfig() else { return }
        do {
            // An unchanged token is left alone: it also looks empty when the Keychain cannot be read.
            try appState.upsertNode(node, token: cleanToken == storedToken ? nil : cleanToken)
            dismiss()
        } catch {
            isTestSuccessful = false
            testStatus = String(localized: "保存失败：\(error.localizedDescription)")
        }
    }
}
