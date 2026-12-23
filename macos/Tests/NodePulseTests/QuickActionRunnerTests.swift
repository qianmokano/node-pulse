import Foundation
import NodePulseCore
import Testing

@Suite("Quick Actions & iTerm2 SSH Safety")
struct QuickActionRunnerTests {
    @Test("Validates safe SSH targets and rejects shell injection")
    func validatesSSHTargets() throws {
        #expect(QuickActionRunner.isSafeSSHTarget("mini") == true)
        #expect(QuickActionRunner.isSafeSSHTarget("admin@203.0.113.10 -p 2222") == true)
        #expect(QuickActionRunner.isSafeSSHTarget("-p 2222 root@100.64.0.13") == true)

        #expect(QuickActionRunner.isSafeSSHTarget("") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("mini; rm -rf /") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("$(whoami)@host") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("-o ProxyCommand=evil host") == false)
        #expect(QuickActionRunner.isSafeSSHTarget("host -p 99999") == false)

        let cmd = try QuickActionRunner.buildSSHCommand(target: "admin@203.0.113.10 -p 2222")
        #expect(cmd == "ssh 'admin@203.0.113.10' '-p' '2222'")
    }

    @Test("Generates iTerm2 AppleScript with properly escaped SSH command")
    func generatesITerm2Script() {
        let script = QuickActionRunner.iTerm2AppleScript(command: "ssh 'mini'")
        #expect(script.contains("tell application id \"com.googlecode.iterm2\""))
        #expect(script.contains("create tab with default profile command \"ssh 'mini'\""))
        #expect(script.contains("create window with default profile command \"ssh 'mini'\""))
    }

    @Test("Maps the system's default app to a supported terminal")
    func mapsBundleIdentifiers() {
        #expect(TerminalApp(bundleIdentifier: "com.googlecode.iterm2") == .iTerm2)
        #expect(TerminalApp(bundleIdentifier: "io.appmakes.otty") == .otty)
        #expect(TerminalApp(bundleIdentifier: "com.apple.terminal") == .terminal)
        #expect(TerminalApp(bundleIdentifier: "com.termius.mac") == nil)
        #expect(QuickActionRunner.resolveTerminal(.system) != .system)
        #expect(QuickActionRunner.systemTerminal(bundleIdentifier: "com.googlecode.iterm2") == .iTerm2)
        #expect(QuickActionRunner.systemTerminal(bundleIdentifier: "com.termius.mac") == .terminal)
        // Warp cannot be told to run a command, so following the system must not pick it.
        #expect(QuickActionRunner.systemTerminal(bundleIdentifier: "dev.warp.Warp-Stable") == .terminal)
    }

    @Test("Falls back to Terminal when the chosen terminal is not installed")
    func fallsBackWhenNotInstalled() {
        for terminal in TerminalApp.allCases where terminal != .system {
            #expect(QuickActionRunner.resolveTerminal(terminal, isInstalled: { _ in true }) == terminal)
            #expect(QuickActionRunner.resolveTerminal(terminal, isInstalled: { _ in false }) == .terminal)
        }
    }

    @Test("Default settings follow the system terminal and minimal menu bar")
    func defaultsMatchPreferences() {
        let settings = AppSettings()
        #expect(settings.terminalApp == .system)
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
