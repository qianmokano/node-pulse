import NodePulseCore
import SwiftUI

struct AgentInstallSheet: View {
    enum TargetOS: String, CaseIterable, Identifiable {
        case linux = "Linux (systemd)"
        case macos = "macOS Apple Silicon"
        var id: String { rawValue }
        var key: String { self == .linux ? "linux" : "macos" }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var targetOS: TargetOS = .linux
    @State private var listenMode: String = "auto-tailscale"
    @State private var port: String = "9199"
    @State private var token: String = QuickActionRunner.generateSecureToken()
    @State private var copiedCommand = false
    @State private var copiedToken = false

    /// Pasted tokens often come with a space or line break.
    private var cleanToken: String {
        token.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var cleanListen: String {
        listenMode.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Nil while it is needed but invalid. An explicit address contains the port that counts.
    private var portNumber: Int? {
        NodeConfig.parsePort(port) ?? (QuickActionRunner.isAutoListenAddress(cleanListen) ? nil : 9199)
    }

    private var inputError: String? {
        if !QuickActionRunner.isValidListenAddress(cleanListen) {
            return String(localized: "监听地址必须是 auto-tailscale 或 IP:端口（如 192.168.1.10:9199），且不能是 0.0.0.0 或 [::]")
        }
        if portNumber == nil { return String(localized: "端口必须是 1 到 65535 之间的数字") }
        if !QuickActionRunner.isValidAgentToken(cleanToken) {
            return String(localized: "Token 至少需要 16 个字符，且不能包含空格、引号、反斜杠或中文等特殊字符")
        }
        return nil
    }

    /// Nil while an input is invalid.
    private var commandText: String? {
        guard inputError == nil, let portNumber else { return nil }
        return QuickActionRunner.buildAgentInstallCommand(
            os: targetOS.key,
            token: cleanToken,
            listen: cleanListen,
            port: portNumber
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("生成远端 pulse-agent 安装命令")
                    .font(.headline)
                Text("默认仅监听本机 Tailscale 地址（100.64.0.0/10），确保内网隔离安全。")
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
                Text("请先在远端机器克隆 node-pulse 仓库，进入 agent 目录运行 cargo build --release，再在该目录执行下面的命令。")
                    .font(.pulse(.caption))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            GlassSegmentedControl(
                options: TargetOS.allCases,
                selection: $targetOS,
                label: \.rawValue
            )

            HStack(spacing: 8) {
                TextField("监听策略（auto-tailscale 或 127.0.0.1:9199）", text: $listenMode)
                    .textFieldStyle(.roundedBorder)
                TextField("端口", text: $port)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 72)
                    .disabled(!QuickActionRunner.isAutoListenAddress(cleanListen))
            }

            HStack(spacing: 8) {
                TextField("随机 Token", text: $token)
                    .font(.system(.caption, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
                Button("重新生成") {
                    token = QuickActionRunner.generateSecureToken()
                    copiedCommand = false
                    copiedToken = false
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
            }

            Text(commandText ?? inputError ?? "")
                .foregroundStyle(commandText == nil ? .red : .primary)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pulseCardSurface(cornerMinimum: 12)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                        .keyboardShortcut(.cancelAction)

                    Spacer()

                    Button(copiedToken ? "已复制 Token ✓" : "复制 Token") {
                        QuickActionRunner.copyToClipboard(cleanToken)
                        copiedToken = true
                    }
                    .disabled(!QuickActionRunner.isValidAgentToken(cleanToken))
                    .buttonStyle(.glass)
                    .buttonBorderShape(.capsule)

                    Button(copiedCommand ? "已复制命令 ✓" : "复制安装命令") {
                        guard let commandText else { return }
                        QuickActionRunner.copyToClipboard(commandText)
                        copiedCommand = true
                    }
                    .disabled(commandText == nil)
                    .buttonStyle(.glassProminent)
                    .buttonBorderShape(.capsule)
                }
            }
        }
        .padding(18)
        .frame(width: 520)
    }
}
