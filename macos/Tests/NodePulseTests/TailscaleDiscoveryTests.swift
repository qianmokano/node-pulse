import Foundation
import NodePulseCore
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
}
