import AppKit
import Foundation
import UniformTypeIdentifiers

public enum QuickActionError: Error, LocalizedError, Sendable {
    case invalidSSHTarget(String)
    case terminalLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidSSHTarget(let target):
            return String(localized: "SSH 目标格式不合法：\(target)")
        case .terminalLaunchFailed(let msg):
            return String(localized: "启动终端失败：\(msg)")
        }
    }
}

public enum QuickActionRunner {
    /// Validates that an SSH target string only contains safe host/user/port flags (no shell metacharacters).
    public static func isSafeSSHTarget(_ target: String) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { return false }
        let forbidden = CharacterSet(charactersIn: ";|&`$><(){}[]\\!\"'\n\r\t")
        if trimmed.rangeOfCharacter(from: forbidden) != nil {
            return false
        }
        let tokens = trimmed.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return false }
        var idx = 0
        while idx < tokens.count {
            let tok = tokens[idx]
            if tok == "-p" {
                guard idx + 1 < tokens.count, let port = Int(tokens[idx + 1]), (1...65535).contains(port) else {
                    return false
                }
                idx += 2
            } else if tok.hasPrefix("-") {
                return false
            } else {
                idx += 1
            }
        }
        return true
    }

    /// Parses a validated SSH target into argv tokens suitable for `Process` execution.
    public static func parseSSHArguments(_ target: String) -> [String] {
        target
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ")
            .map(String.init)
    }

    /// Builds a safely POSIX-quoted `ssh ...` command string for terminal invocation or clipboard copy.
    public static func buildSSHCommand(target: String) throws -> String {
        guard isSafeSSHTarget(target) else {
            throw QuickActionError.invalidSSHTarget(target)
        }
        let args = parseSSHArguments(target).map(shellQuote)
        return "ssh " + args.joined(separator: " ")
    }

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func escapeForAppleScript(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Generates AppleScript for iTerm2 to open a new tab (or window) and run the SSH command.
    /// Targets the bundle ID because the app's name differs between installs ("iTerm" or "iTerm2").
    public static func iTerm2AppleScript(command: String) -> String {
        let escaped = escapeForAppleScript(command)
        return """
        tell application id "com.googlecode.iterm2"
            activate
            if (count of windows) is 0 then
                create window with default profile command "\(escaped)"
            else
                tell current window
                    create tab with default profile command "\(escaped)"
                end tell
            end if
        end tell
        """
    }

    public static func terminalAppAppleScript(command: String) -> String {
        let escaped = escapeForAppleScript(command)
        return """
        tell application "Terminal"
            activate
            do script "\(escaped)"
        end tell
        """
    }

    /// Otty accepts Terminal's `do script`, which opens a new window.
    public static func ottyAppleScript(command: String) -> String {
        let escaped = escapeForAppleScript(command)
        return """
        tell application id "io.appmakes.otty"
            activate
            do script "\(escaped)"
        end tell
        """
    }

    /// macOS has no "default terminal" setting. Terminals that offer to become the default register
    /// as the handler for executables, so that handler is used. `ssh://` is not a good signal: it can
    /// belong to an SSH client that cannot run a command.
    /// A chosen terminal that is not installed also falls back to Terminal.
    public static func resolveTerminal(
        _ terminal: TerminalApp,
        isInstalled: (String) -> Bool = isAppInstalled
    ) -> TerminalApp {
        if let bundleID = terminal.bundleIdentifier {
            return isInstalled(bundleID) ? terminal : .terminal
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(toOpen: .unixExecutable),
              let bundleID = Bundle(url: appURL)?.bundleIdentifier else { return .terminal }
        return systemTerminal(bundleIdentifier: bundleID)
    }

    /// Falls back to Terminal for apps that are unsupported or cannot be told to run a command.
    public static func systemTerminal(bundleIdentifier: String) -> TerminalApp {
        guard let app = TerminalApp(bundleIdentifier: bundleIdentifier), app.canRunCommands else { return .terminal }
        return app
    }

    /// Suspends until the terminal has accepted the command, which can take as long as the user needs
    /// to answer the automation permission prompt.
    @MainActor
    public static func openSSH(target: String, terminal: TerminalApp) async throws {
        let command = try buildSSHCommand(target: target)

        switch resolveTerminal(terminal) {
        case .otty:
            try await runAppleScript(ottyAppleScript(command: command))
        case .iTerm2:
            try await runAppleScript(iTerm2AppleScript(command: command))
        case .terminal, .system:
            try await runAppleScript(terminalAppAppleScript(command: command))
        case .ghostty:
            try launchProcess(
                executable: "/usr/bin/open",
                arguments: ["-na", "Ghostty", "--args", "-e", "/bin/zsh", "-lc", command]
            )
        case .warp:
            copyToClipboard(command)
            try launchProcess(executable: "/usr/bin/open", arguments: ["-a", "Warp"])
        case .wezterm:
            try launchProcess(
                executable: "/usr/bin/open",
                arguments: ["-na", "WezTerm", "--args", "start", "--", "/bin/zsh", "-lc", command]
            )
        }
    }

    public static func copyToClipboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    public static func openURL(_ urlString: String) {
        guard let url = URL(string: urlString),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return }
        NSWorkspace.shared.open(url)
    }

    public static func generateSecureToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Whether the agent and its installers accept `token`. They need 16 characters, write it into a quoted
    /// string of the configuration, and compare it with an HTTP header.
    public static func isValidAgentToken(_ token: String) -> Bool {
        token.count >= 16 && token.unicodeScalars.allSatisfy {
            ("!"..."~").contains($0) && $0 != "\"" && $0 != "\\"
        }
    }

    /// For the `agent` folder of the repository, after `cargo build --release`.
    /// Without a comment line, which zsh would try to run.
    public static func buildAgentInstallCommand(
        os: String,
        token: String,
        listen: String = "auto-tailscale",
        port: Int = 9199
    ) -> String {
        let safeToken = shellQuote(token)
        let safeListen = shellQuote(listen)
        if os.lowercased().contains("mac") || os.lowercased().contains("darwin") {
            return "PULSE_TOKEN=\(safeToken) PULSE_LISTEN=\(safeListen) PULSE_PORT=\(port) ./deploy/launchd/install-macos.sh target/release/pulse-agent"
        }
        return "sudo PULSE_TOKEN=\(safeToken) PULSE_LISTEN=\(safeListen) PULSE_PORT=\(port) ./deploy/systemd/install-linux.sh target/release/pulse-agent"
    }

    public static func isAppInstalled(bundleIdentifier: String) -> Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) != nil
    }

    private static func runAppleScript(_ source: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let stderr = Pipe()
        process.standardError = stderr
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            process.terminationHandler = { _ in continuation.resume() }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: QuickActionError.terminalLaunchFailed(error.localizedDescription))
            }
        }
        if process.terminationStatus != 0 {
            let msg = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "osascript error"
            throw QuickActionError.terminalLaunchFailed(msg)
        }
    }

    private static func launchProcess(executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        do {
            try process.run()
        } catch {
            throw QuickActionError.terminalLaunchFailed(error.localizedDescription)
        }
    }
}
