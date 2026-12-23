import Foundation
import Testing
@testable import NodePulseCore

@Suite("Private Network Guard")
struct PrivateNetworkTests {
    @Test("Accepts loopback, LAN, and Tailscale hosts", arguments: [
        "127.0.0.1", "10.0.0.2", "172.16.0.1", "172.31.255.1", "192.168.1.10", "169.254.1.1",
        "100.64.0.1", "100.127.255.254", "::1", "[fd7a:115c:a1e0::1]", "fe80::1%en0",
        "localhost", "mini", "mini.local", "mini.tail1234.ts.net", "MINI.TS.NET."
    ])
    func acceptsPrivate(host: String) {
        #expect(PrivateNetwork.isPrivateHost(host))
    }

    @Test("Rejects public hosts and numeric IPv4 aliases", arguments: [
        "", "8.8.8.8", "100.63.255.255", "100.128.0.1", "172.32.0.1", "2001:4860:4860::8888",
        "agent.example.com", "ts.net.example.com", "10.0.0.1.example.com", "134744072", "0x8080808", "8.526344"
    ])
    func rejectsPublic(host: String) {
        #expect(!PrivateNetwork.isPrivateHost(host))
    }

    @Test("Refuses to send a token to a public host over HTTP")
    func clientRefusesPublicHTTP() async {
        let node = NodeConfig(
            name: "public",
            connection: .direct(baseURL: "agent.invalid:9199", allowInsecureTLS: false)
        )
        do {
            _ = try await NodeStreamClient().fetchSummary(node: node, token: "test-token")
            Issue.record("expected insecurePublicHTTP")
        } catch NodeClientError.insecurePublicHTTP(let host) {
            #expect(host == "agent.invalid")
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test("Only public HTTPS hosts may use the system proxy", arguments: [
        ("http://100.64.0.2:9199", false), ("http://127.0.0.1:9199", false),
        ("https://192.168.1.2", false), ("https://example.com", true)
    ])
    func systemProxy(url: String, expected: Bool) throws {
        #expect(NodeStreamClient.usesSystemProxy(for: try #require(URL(string: url))) == expected)
    }
}
