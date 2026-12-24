import Foundation
import NodePulseCore
import Testing

@Suite("Quick Actions & SSH Target Safety")
struct QuickActionRunnerTests {
    @Test("Validates safe SSH targets and rejects shell injection")
    func validatesSSHTargets() {
        #expect(QuickActionRunner.isSafeSSHTarget("mini") == true)
        #expect(QuickActionRunner.isSafeSSHTarget("admin@203.0.113.10 -p 2222") == true)
        #expect(QuickActionRunner.isSafeSSHTarget("-p 2222 root@100.64.0.13") == true)

        #expect(QuickActionRunner.isSafeSSHTarget("") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("mini; rm -rf /") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("$(whoami)@host") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("-o ProxyCommand=evil host") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("host -p 99999") == false)
        #expect(QuickActionRunner.parseSSHArguments(" admin@203.0.113.10 -p 2222 ") == ["admin@203.0.113.10", "-p", "2222"])
    }

    @Test("Default settings use the minimal menu bar")
    func defaultsMatchPreferences() {
        let settings = AppSettings()
        #expect(settings.menuBarDisplayMode == .minimal)
    }

    @Test("The install command is a single line that any shell can run", arguments: ["linux", "macos"])
    func installCommand(os: String) {
        let command = QuickActionRunner.buildAgentInstallCommand(os: os, token: "t")
        #expect(!command.contains("\n") && !command.contains("#"))
    }

    @Test("The install command names a script that exists in the agent folder", arguments: ["linux", "macos"])
    func installScriptExists(os: String) throws {
        let command = QuickActionRunner.buildAgentInstallCommand(os: os, token: "t")
        #expect(command.hasSuffix(" target/release/pulse-agent"))
        let script = try #require(command.split(separator: " ").first { $0.hasSuffix(".sh") })
        let agent = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("agent")
        #expect(FileManager.default.isExecutableFile(atPath: agent.appendingPathComponent(String(script)).path))
    }

    @Test("Accepts only tokens that the agent accepts too")
    func agentTokens() {
        #expect(QuickActionRunner.isValidAgentToken(QuickActionRunner.generateSecureToken()))
        for token in ["", "short", "with a space 0123456789", "quote\"0123456789abc", "back\\slash0123456789", "令牌0123456789abcdef"] {
            #expect(!QuickActionRunner.isValidAgentToken(token), "\(token)")
        }
    }

    @Test("Recognizes the scheme of a direct address in any case", arguments: [
        ("HTTPS://example.com", "HTTPS://example.com"), ("http://192.0.2.1:9199", "http://192.0.2.1:9199"),
        ("192.0.2.1:9199", "http://192.0.2.1:9199"), ("ftp://example.com", nil)
    ])
    func directAddress(text: String, url: String?) {
        let connection = ConnectionMode.direct(baseURL: text, allowInsecureTLS: false)
        #expect(connection.resolvedDirectBaseURL()?.absoluteString == url)
        #expect(connection.hasValidAddress == (url != nil))
    }

    @Test("An empty address is not valid")
    func emptyAddress() {
        #expect(!ConnectionMode.tailscale(host: " ", port: 9199).hasValidAddress)
        #expect(!ConnectionMode.direct(baseURL: "", allowInsecureTLS: false).hasValidAddress)
        #expect(!ConnectionMode.direct(baseURL: "https://", allowInsecureTLS: false).hasValidAddress)
        #expect(!ConnectionMode.sshTunnel(sshHost: "", remotePort: 9199).hasValidAddress)
        #expect(ConnectionMode.tailscale(host: "fd7a:115c:a1e0::5", port: 9199).hasValidAddress)
        #expect(ConnectionMode.sshTunnel(sshHost: "mini", remotePort: 9199).hasValidAddress)
    }

    @Test("Accepts only valid ports", arguments: [("9199", 9199), (" 80 ", 80), ("", nil), ("0", nil), ("65536", nil), ("91x", nil)])
    func ports(text: String, port: Int?) {
        #expect(NodeConfig.parsePort(text) == port)
    }
}
