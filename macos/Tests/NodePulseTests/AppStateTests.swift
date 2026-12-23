import Foundation
import Network
@testable import NodePulse
import NodePulseCore
import Testing

private final class MemoryTokenStore: TokenStore {
    func saveToken(_ token: String, for nodeID: UUID) throws {}
    func loadToken(for nodeID: UUID) -> String? { "token" }
    func deleteToken(for nodeID: UUID) {}
}

/// Answers each request by path, then closes the connection.
private actor LocalServer {
    struct Reply: Sendable {
        var status = "200 OK"
        var body = Data()
        var delay: Duration = .zero
    }

    private let listener: NWListener
    private let reply: @Sendable (_ path: String, _ count: Int) -> Reply
    private(set) var counts: [String: Int] = [:]

    init(reply: @escaping @Sendable (_ path: String, _ count: Int) -> Reply) throws {
        self.reply = reply
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    func start() async throws -> ConnectionMode {
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .global())
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
                let head = String(decoding: data ?? Data(), as: UTF8.self)
                let target = head.split(separator: " ").dropFirst().first ?? ""
                let path = String(target.prefix { $0 != "?" })
                Task { await self?.answer(connection, path: path) }
            }
        }
        listener.start(queue: .global())
        while listener.state != .ready { try await Task.sleep(for: .milliseconds(10)) }
        return .direct(baseURL: "http://127.0.0.1:\(listener.port!.rawValue)", allowInsecureTLS: false)
    }

    private func answer(_ connection: NWConnection, path: String) async {
        counts[path, default: 0] += 1
        let reply = reply(path, counts[path]!)
        try? await Task.sleep(for: reply.delay)
        let head = "HTTP/1.1 \(reply.status)\r\nContent-Length: \(reply.body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + reply.body, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    func stop() { listener.cancel() }
}

@MainActor
@Suite("App State")
struct AppStateTests {
    private func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protocol/fixtures/\(name)"))
    }

    private func makeState() -> AppState {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NodePulse-\(UUID().uuidString)")
        return AppState(configStore: ConfigStore(baseDirectory: directory), tokenStore: MemoryTokenStore())
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        for _ in 0..<300 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out")
    }

    @Test("A refresh sent before an edit cannot change the edited node")
    func editDuringRefresh() async throws {
        let summary = try fixture("summary.json")
        let oldServer = try LocalServer { _, _ in .init(status: "500 Error", delay: .milliseconds(500)) }
        let newServer = try LocalServer { _, _ in .init(body: summary) }
        let state = makeState()
        var node = NodeConfig(name: "n", connection: try await oldServer.start())
        state.upsertNode(node, token: nil)
        state.refreshNow(node: node)

        node.connection = try await newServer.start()
        state.upsertNode(node, token: nil)
        #expect(state.refreshingNodeIDs.isEmpty)
        try await waitUntil { state.runtimeStates[node.id]?.status == .online }

        try await Task.sleep(for: .milliseconds(800))
        #expect(state.runtimeStates[node.id]?.status == .online)
        #expect(state.toastMessage == nil)
        await state.shutdown()
        await oldServer.stop()
        await newServer.stop()
    }

    @Test("A stream without node data goes offline and backs off, and a successful refresh reconnects it")
    func streamBackoff() async throws {
        let snapshot = try fixture("snapshot-macos.json")
        let server = try LocalServer { path, _ in
            path == "/v1/snapshot" ? .init(body: snapshot) : .init(body: Data("<html></html>".utf8))
        }
        let state = makeState()
        let node = NodeConfig(name: "n", connection: try await server.start())
        state.setPopoverVisible(true)
        state.upsertNode(node, token: nil)
        try await waitUntil { state.runtimeStates[node.id]?.offlineReason != nil }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await server.counts["/v1/stream"] == 1)

        // The second failure starts a 2-second wait, so a quick third request comes from the refresh.
        try await waitUntil { await server.counts["/v1/stream"] == 2 }
        try await Task.sleep(for: .milliseconds(200))
        state.refreshNow(node: node)
        try await Task.sleep(for: .milliseconds(700))
        #expect(await server.counts["/v1/stream"] == 3)
        await state.shutdown()
        await server.stop()
    }
}
