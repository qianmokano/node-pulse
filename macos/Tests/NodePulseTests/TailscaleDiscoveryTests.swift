import Foundation
@testable import NodePulseCore
import Testing

@Suite("Tailscale Discovery Parser")
struct TailscaleDiscoveryTests {
    @Test("Parses tailscale status --json and sorts online remote peers first")
    func parsesPeersAndSorts() throws {
        let json = """
        {
          "Self": {
            "ID": "self-1",
            "HostName": "macbook-pro",
            "DNSName": "macbook-pro.tailnet.ts.net.",
            "OS": "macOS",
            "TailscaleIPs": ["100.64.0.10", "fd7a:115c:a1e0::10"],
            "Online": true
          },
          "Peer": {
            "peer-off": {
              "ID": "p2",
              "HostName": "old-box",
              "DNSName": "old-box.tailnet.ts.net.",
              "OS": "linux",
              "TailscaleIPs": ["100.64.0.99"],
              "Online": false
            },
            "peer-mini": {
              "ID": "p1",
              "HostName": "mac-mini",
              "DNSName": "mac-mini.tailnet.ts.net.",
              "OS": "macOS",
              "TailscaleIPs": ["100.64.0.13", "fd7a:115c:a1e0::13"],
              "Online": true,
              "Relay": "hkg"
            }
          }
        }
        """

        let peers = try TailscaleStatusParser.parse(data: Data(json.utf8))
        #expect(peers.count == 3)
        // Online remote peer first, then online self, then offline peer
        #expect(peers[0].hostName == "mac-mini")
        #expect(peers[0].ipv4 == "100.64.0.13")
        #expect(peers[0].relay == "hkg")
        #expect(peers[1].isSelf == true)
        #expect(peers[2].online == false)
    }

    @Test("Recognizes a node that was already added by any address of the peer")
    func recognizesAddedNodes() {
        let peer = TailscalePeer(
            id: "p1", hostName: "Mac mini", dnsName: "mac-mini.tailnet.ts.net.",
            ipv4: "100.64.0.13", ipv6: "fd7a:115c:a1e0::13", os: "macOS",
            online: true, isSelf: false, relay: nil, curAddr: nil
        )
        for host in ["100.64.0.13", "fd7a:115c:a1e0::13", "Mac-Mini.tailnet.ts.net", "mac-mini"] {
            #expect(peer.isTarget(of: .tailscale(host: host, port: 9300)), "\(host)")
        }
        #expect(peer.isTarget(of: .direct(baseURL: "100.64.0.13:9199", allowInsecureTLS: false)))
        #expect(!peer.isTarget(of: .tailscale(host: "100.64.0.1", port: 9199)))
        #expect(!peer.isTarget(of: .sshTunnel(sshHost: "mac-mini", remotePort: 9199)))
    }

    private func makeCLI(_ body: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-tailscale-\(UUID().uuidString)")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    @Test("Runs the app's program as a command line tool")
    func setsCLIEnvironment() async throws {
        let cli = try makeCLI(#"[ "$TAILSCALE_BE_CLI" = 1 ] && echo '{"Self":{"ID":"1","HostName":"mac"}}'"#)
        defer { try? FileManager.default.removeItem(at: cli) }
        #expect(try await TailscaleDiscovery.readPeers(cli: cli).map(\.hostName) == ["mac"])
    }

    @Test("Gives up on a program that never answers, even if its child keeps the output open")
    func timesOut() async throws {
        let cli = try makeCLI("/bin/sleep 5\nexit 0")
        defer { try? FileManager.default.removeItem(at: cli) }
        let start = ContinuousClock.now
        await #expect(throws: TailscaleDiscoveryError.self) {
            try await TailscaleDiscovery.readPeers(cli: cli, timeout: .milliseconds(300))
        }
        #expect(ContinuousClock.now - start < .seconds(3))
    }
}
