import Foundation

public struct TailscalePeer: Sendable, Identifiable, Equatable {
    public let id: String
    public let hostName: String
    public let dnsName: String
    public let ipv4: String?
    public let ipv6: String?
    public let os: String
    public let online: Bool
    public let isSelf: Bool
    public let relay: String?
    public let curAddr: String?

    public var preferredAddress: String {
        ipv4 ?? cleanDNSName ?? ipv6 ?? hostName
    }

    public var cleanDNSName: String? {
        let trimmed = dnsName.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Whether `connection` already points to this machine, by any of its addresses or names.
    public func isTarget(of connection: ConnectionMode) -> Bool {
        guard let host = connection.resolvedDirectBaseURL()?.host else { return false }
        let shortName = cleanDNSName?.split(separator: ".").first.map(String.init)
        let addresses = [preferredAddress, ipv4, ipv6, cleanDNSName, shortName].compactMap(\.self)
        let target = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        return addresses.contains { $0.caseInsensitiveCompare(target) == .orderedSame }
    }
}

public enum TailscaleStatusParser {
    private struct RawStatus: Decodable {
        let `Self`: RawPeer?
        let Peer: [String: RawPeer]?
    }

    private struct RawPeer: Decodable {
        let ID: String?
        let HostName: String?
        let DNSName: String?
        let OS: String?
        let TailscaleIPs: [String]?
        let Online: Bool?
        let Relay: String?
        let CurAddr: String?
    }

    public static func parse(data: Data) throws -> [TailscalePeer] {
        let decoded = try JSONDecoder().decode(RawStatus.self, from: data)
        var peers: [TailscalePeer] = []

        if let selfNode = decoded.`Self` {
            peers.append(convert(selfNode, fallbackID: "self", isSelf: true))
        }
        if let peerMap = decoded.Peer {
            for (key, raw) in peerMap {
                peers.append(convert(raw, fallbackID: key, isSelf: false))
            }
        }

        return peers.sorted { lhs, rhs in
            if lhs.online != rhs.online {
                return lhs.online && !rhs.online
            }
            if lhs.isSelf != rhs.isSelf {
                return !lhs.isSelf && rhs.isSelf
            }
            return lhs.hostName.localizedCaseInsensitiveCompare(rhs.hostName) == .orderedAscending
        }
    }

    private static func convert(_ raw: RawPeer, fallbackID: String, isSelf: Bool) -> TailscalePeer {
        let ips = raw.TailscaleIPs ?? []
        let ipv4 = ips.first { !$0.contains(":") }
        let ipv6 = ips.first { $0.contains(":") }
        let host = (raw.HostName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let dns = (raw.DNSName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayHost = host.isEmpty ? (dns.split(separator: ".").first.map(String.init) ?? fallbackID) : host

        return TailscalePeer(
            id: raw.ID ?? fallbackID,
            hostName: displayHost,
            dnsName: dns,
            ipv4: ipv4,
            ipv6: ipv6,
            os: raw.OS ?? "unknown",
            online: isSelf ? true : (raw.Online ?? false),
            isSelf: isSelf,
            relay: raw.Relay?.isEmpty == true ? nil : raw.Relay,
            curAddr: raw.CurAddr?.isEmpty == true ? nil : raw.CurAddr
        )
    }
}
