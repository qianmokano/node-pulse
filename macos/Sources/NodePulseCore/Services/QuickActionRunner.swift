import AppKit
import Foundation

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

    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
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
}
