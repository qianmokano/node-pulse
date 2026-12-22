import Darwin
import Foundation

/// Decides, without DNS lookups, whether a host is on a loopback, LAN, or Tailscale network.
public enum PrivateNetwork {
    private static let privateSuffixes = [".local", ".ts.net", ".lan", ".internal", ".home.arpa", ".localhost"]

    public static func isPrivateHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let zone = host.firstIndex(of: "%") {
            host = String(host[..<zone])
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return false }

        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            return isPrivateIPv4(UInt32(bigEndian: v4.s_addr))
        }

        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            return isPrivateIPv6(withUnsafeBytes(of: v6) { Array($0) })
        }

        if !host.contains(".") {
            // Single-label names (MagicDNS, LAN). Reject numeric forms such as "134744072" or
            // "0x8080808", which resolvers accept as public IPv4 addresses.
            return !host.contains(":") && !host.hasPrefix("0x") && host.contains(where: \.isLetter)
        }
        return privateSuffixes.contains { host.hasSuffix($0) }
    }

    private static func isPrivateIPv4(_ ip: UInt32) -> Bool {
        let a = ip >> 24
        let b = (ip >> 16) & 0xff
        return a == 127 || a == 10
            || (a == 172 && (16...31).contains(b))
            || (a == 192 && b == 168)
            || (a == 169 && b == 254)
            || (a == 100 && (64...127).contains(b)) // Tailscale CGNAT
    }

    private static func isPrivateIPv6(_ bytes: [UInt8]) -> Bool {
        let isLoopback = bytes.dropLast().allSatisfy { $0 == 0 } && bytes.last == 1
        return isLoopback
            || (bytes[0] & 0xfe) == 0xfc // Unique local, includes Tailscale fd7a::/48
            || (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) // Link-local
    }
}
