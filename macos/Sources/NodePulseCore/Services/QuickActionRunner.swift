import AppKit
import Foundation

public enum QuickActionRunner {
    /// Whether an SSH target is exactly one host, with an optional user and port, and no shell metacharacters.
    public static func isSafeSSHTarget(_ target: String) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 256 else { return false }
        let forbidden = CharacterSet(charactersIn: ";|&`$><(){}[]\\!\"'\n\r\t")
        if trimmed.rangeOfCharacter(from: forbidden) != nil {
            return false
        }
        let tokens = trimmed.split(separator: " ").map(String.init)
        var hosts = 0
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
                hosts += 1
                idx += 1
            }
        }
        return hosts == 1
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

    /// The web address that `text` stands for, with https unless it names a scheme. Nil if it is not one.
    public static func webURL(_ text: String) -> URL? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // After a slash, question mark or hash, "://" belongs to an address inside the path or query.
        let hasScheme = clean.range(of: "^[^/?#]*://", options: .regularExpression) != nil
        guard let url = URL(string: hasScheme ? clean : "https://\(clean)"),
              ["http", "https"].contains(url.scheme?.lowercased()),
              url.host?.isEmpty == false else { return nil }
        return url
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

    /// Whether the agent can listen on `address` with the configuration its installers write, which does
    /// not allow all interfaces.
    public static func isValidListenAddress(_ address: String) -> Bool {
        if isAutoListenAddress(address) { return true }
        guard let colon = address.lastIndex(of: ":") else { return false }
        let port = address[address.index(after: colon)...]
        guard port.allSatisfy({ ("0"..."9").contains($0) }), NodeConfig.parsePort(String(port)) != nil else {
            return false
        }
        let host = address[..<colon]
        if host.hasPrefix("["), host.hasSuffix("]") {
            return isValidListenIPv6(host.dropFirst().dropLast())
        }
        var ip = in_addr()
        return !hasLeadingZero(host) && inet_pton(AF_INET, String(host), &ip) == 1 && ip.s_addr != 0
    }

    /// The agent accepts less than `inet_pton`: an interface only by number, and no group of more than four digits.
    private static func isValidListenIPv6(_ text: Substring) -> Bool {
        var address = text
        if let percent = text.firstIndex(of: "%") {
            let scope = text[text.index(after: percent)...]
            guard scope.allSatisfy({ ("0"..."9").contains($0) }), UInt32(scope) != nil else { return false }
            address = text[..<percent]
        }
        guard address.split(separator: ":").allSatisfy({ $0.contains(".") ? !hasLeadingZero($0) : $0.count <= 4 }) else {
            return false
        }
        var ip = in6_addr()
        guard inet_pton(AF_INET6, String(address), &ip) == 1 else { return false }
        let bytes = withUnsafeBytes(of: ip) { Array($0) }
        // `::ffff:0.0.0.0` is the IPv4 wildcard in IPv6 notation.
        let isMappedIPv4 = bytes[..<12] == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff]
        return bytes[(isMappedIPv4 ? 12 : 0)...].contains { $0 != 0 }
    }

    /// The agent rejects leading zeros in IPv4 addresses, which `inet_pton` allows.
    private static func hasLeadingZero(_ ipv4: Substring) -> Bool {
        ipv4.split(separator: ".").contains { $0.count > 1 && $0.hasPrefix("0") }
    }

    /// Only this address uses the separate port. Any other contains its own.
    public static func isAutoListenAddress(_ address: String) -> Bool {
        address.lowercased() == "auto-tailscale"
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
