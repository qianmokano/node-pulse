import NodePulseCore
import SwiftUI

struct AgentInstallSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var targetOS: String = "linux"
    @State private var listenMode: String = "auto-tailscale"
    @State private var port: String = "9199"
    @State private var token: String = QuickActionRunner.generateSecureToken()
    @State private var copied = false

    private var commandText: String {
        QuickActionRunner.buildAgentInstallCommand(
            os: targetOS,
            token: token,
            listen: listenMode,
            port: Int(port) ?? 9199
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("生成远端 pulse-agent 安装命令")
                .font(.headline)

            Picker("目标系统", selection: $targetOS) {
                Text("Linux (systemd)").tag("linux")
                Text("macOS Apple Silicon (LaunchAgent)").tag("macos")
            }
            .pickerStyle(.segmented)

            HStack {
                TextField("监听策略（auto-tailscale 或 127.0.0.1:9199）", text: $listenMode)
                TextField("端口", text: $port)
                    .frame(width: 72)
            }

            HStack {
                TextField("随机 Token", text: $token)
                    .font(.system(.caption, design: .monospaced))
                Button("重新生成") {
                    token = QuickActionRunner.generateSecureToken()
                }
            }

            Text(commandText)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))

            HStack {
                Button("关闭") { dismiss() }
                Spacer()
                Button("复制 Token") {
                    QuickActionRunner.copyToClipboard(token)
                }
                Button(copied ? "已复制命令 ✓" : "复制安装命令") {
                    QuickActionRunner.copyToClipboard(commandText)
                    copied = true
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(16)
        .frame(width: 500)
    }
}
