import Foundation
import Network
@testable import NodePulse
import NodePulseCore
import Synchronization
import Testing

private final class MemoryTokenStore: TokenStore {
    func saveToken(_ token: String, for nodeID: UUID) throws {}
    func loadToken(for nodeID: UUID) -> String? { "token" }
    func deleteToken(for nodeID: UUID) {}
}

private final class RecordingTokenStore: TokenStore {
    private let tokens = Mutex<[UUID: String]>([:])
    func saveToken(_ token: String, for nodeID: UUID) throws { tokens.withLock { $0[nodeID] = token } }
    func loadToken(for nodeID: UUID) -> String? { tokens.withLock { $0[nodeID] } }
    func deleteToken(for nodeID: UUID) { _ = tokens.withLock { $0.removeValue(forKey: nodeID) } }
}

private final class FailingTokenStore: TokenStore {
    func saveToken(_ token: String, for nodeID: UUID) throws { throw KeychainError.unexpectedStatus(-25308) }
    func loadToken(for nodeID: UUID) -> String? { nil }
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

    private func makeState(client: NodeStreamClient = NodeStreamClient()) -> AppState {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NodePulse-\(UUID().uuidString)")
        let state = AppState(
            configStore: ConfigStore(baseDirectory: directory), tokenStore: MemoryTokenStore(), client: client
        )
        // Notifications crash in a test host that is not an app.
        state.updateSettings { $0.alertsEnabled = false }
        return state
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
        try state.upsertNode(node, token: nil)
        state.refreshNow(node: node)

        node.connection = try await newServer.start()
        try state.upsertNode(node, token: nil)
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
        try state.upsertNode(node, token: nil)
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

    @Test("A successful refresh replaces a stream that is stuck connecting")
    func stuckStream() async throws {
        let snapshot = try fixture("snapshot-macos.json")
        let server = try LocalServer { path, _ in
            path == "/v1/snapshot" ? .init(body: snapshot) : .init(delay: .seconds(20))
        }
        let state = makeState()
        let node = NodeConfig(name: "n", connection: try await server.start())
        state.setPopoverVisible(true)
        try state.upsertNode(node, token: nil)
        try await waitUntil { await server.counts["/v1/stream"] == 1 }
        state.refreshNow(node: node)
        try await waitUntil { await server.counts["/v1/stream"] == 2 }
        await state.shutdown()
        await server.stop()
    }

    @Test("Changing the address clears the old machine's values, while renaming keeps them")
    func editClearsValues() async throws {
        let summary = try fixture("summary.json")
        let server = try LocalServer { _, _ in .init(body: summary) }
        let state = makeState()
        var node = NodeConfig(name: "n", connection: try await server.start())
        try state.upsertNode(node, token: nil)
        try await waitUntil { state.runtimeStates[node.id]?.status == .online }

        node.name = "renamed"
        try state.upsertNode(node, token: nil)
        #expect(state.runtimeStates[node.id]?.summary != nil)

        node.connection = .direct(baseURL: "http://127.0.0.1:1", allowInsecureTLS: false)
        try state.upsertNode(node, token: nil)
        #expect(state.runtimeStates[node.id] == NodeRuntimeState())
        await state.shutdown()
        await server.stop()
    }

    @Test("Only settings that affect monitoring reconnect the nodes")
    func settingsReconnect() async throws {
        let summary = try fixture("summary.json")
        let server = try LocalServer { _, _ in .init(body: summary) }
        let state = makeState()
        let node = NodeConfig(name: "n", connection: try await server.start())
        try state.upsertNode(node, token: nil)
        try await waitUntil { state.runtimeStates[node.id]?.status == .online }

        state.updateSettings { $0.cpuAlertThreshold = 75 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(await server.counts["/v1/summary"] == 1)

        state.updateSettings { $0.backgroundPollSeconds = 60 }
        try await waitUntil { await server.counts["/v1/summary"] == 2 }
        await state.shutdown()
        await server.stop()
    }

    @Test("A node is not saved when its token cannot be stored")
    func tokenSaveFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NodePulse-\(UUID().uuidString)")
        let state = AppState(configStore: ConfigStore(baseDirectory: directory), tokenStore: FailingTokenStore())
        let node = NodeConfig(name: "n", connection: .tailscale(host: "100.64.0.2", port: 9199), isEnabled: false)
        #expect(throws: KeychainError.self) { try state.upsertNode(node, token: "secret") }
        #expect(state.nodes.isEmpty)
    }

    @Test("Tunnels end when the node stops using SSH and when the app quits", arguments: [false, true])
    func tunnelCleanup(quits: Bool) async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let state = makeState(client: NodeStreamClient(tunnelManager: SSHTunnelManager(sshExecutable: ssh)))
        var node = NodeConfig(name: "n", connection: .sshTunnel(sshHost: "silent", remotePort: 9199))
        try state.upsertNode(node, token: nil)
        try await waitUntil { !fakeSSHProcessIDs(ssh).isEmpty }
        let pid = try #require(fakeSSHProcessIDs(ssh).first)
        #expect(kill(pid, 0) == 0)

        if quits {
            state.shutdownAndWait()
        } else {
            node.connection = .direct(baseURL: "http://127.0.0.1:1", allowInsecureTLS: false)
            try state.upsertNode(node, token: nil)
        }
        try await waitUntil { kill(pid, 0) != 0 }
        await state.shutdown()
    }

    @Test("Data of an unknown protocol version is reported instead of connecting forever", arguments: [false, true])
    func incompatibleAgent(popoverVisible: Bool) async throws {
        func newer(_ data: Data) -> Data {
            Data(String(decoding: data, as: UTF8.self)
                .replacing("\"schemaVersion\": 1", with: "\"schemaVersion\": 2").replacing("\n", with: "").utf8)
        }
        let summary = newer(try fixture("summary.json"))
        let snapshot = newer(try fixture("snapshot-macos.json"))
        let stream = Data("event: bootstrap\ndata: {\"history\":[],\"snapshot\":".utf8) + snapshot + Data("}\n\n".utf8)
        let server = try LocalServer { path, _ in .init(body: path == "/v1/stream" ? stream : summary) }
        let state = makeState()
        let node = NodeConfig(name: "n", connection: try await server.start())
        state.setPopoverVisible(popoverVisible)
        try state.upsertNode(node, token: nil)
        try await waitUntil { state.runtimeStates[node.id]?.offlineReason != nil }
        #expect(state.runtimeStates[node.id]?.offlineReason == OfflineReason(error: NodeClientError.incompatibleData))
        await state.shutdown()
        await server.stop()
    }

    @Test("Waking replaces tunnels from before sleep")
    func wakeReplacesTunnels() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let state = makeState(client: NodeStreamClient(tunnelManager: SSHTunnelManager(sshExecutable: ssh)))
        let node = NodeConfig(name: "n", connection: .sshTunnel(sshHost: "silent", remotePort: 9199))
        try state.upsertNode(node, token: nil)
        try await waitUntil { !fakeSSHProcessIDs(ssh).isEmpty }
        let old = try #require(fakeSSHProcessIDs(ssh).first)

        state.handleSleep()
        await state.handleWake()
        try await waitUntil { kill(old, 0) != 0 && fakeSSHProcessIDs(ssh).count == 2 }
        await state.shutdown()
    }

    @Test("A cleared token is deleted, and a nil token keeps the stored one")
    func clearedToken() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NodePulse-\(UUID().uuidString)")
        let tokens = RecordingTokenStore()
        let state = AppState(configStore: ConfigStore(baseDirectory: directory), tokenStore: tokens)
        let node = NodeConfig(name: "n", connection: .tailscale(host: "100.64.0.2", port: 9199), isEnabled: false)
        try state.upsertNode(node, token: "secret")
        try state.upsertNode(node, token: nil)
        #expect(tokens.loadToken(for: node.id) == "secret")
        try state.upsertNode(node, token: "")
        #expect(tokens.loadToken(for: node.id) == nil)
    }

    @Test("A change that cannot be saved is reported and not applied")
    func saveFailure() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NodePulse-\(UUID().uuidString)")
        let tokens = RecordingTokenStore()
        let state = AppState(configStore: ConfigStore(baseDirectory: directory), tokenStore: tokens)
        var node = NodeConfig(name: "n", connection: .tailscale(host: "100.64.0.2", port: 9199), isEnabled: false)
        try state.upsertNode(node, token: "old")

        // A file in place of the directory makes every write fail.
        try FileManager.default.removeItem(at: directory)
        try Data().write(to: directory)
        defer { try? FileManager.default.removeItem(at: directory) }
        node.name = "renamed"
        #expect(throws: (any Error).self) { try state.upsertNode(node, token: "new") }
        #expect(state.nodes.map(\.name) == ["n"])
        #expect(tokens.loadToken(for: node.id) == "old")

        state.deleteNode(id: node.id)
        #expect(state.nodes.count == 1)
        #expect(tokens.loadToken(for: node.id) == "old")
        #expect(state.saveError != nil)
    }

    @Test("Pinning another node in the editor ends the fast polling of the old one, and deleting it resumes it")
    func pinnedPolling() async throws {
        let summary = try fixture("summary.json")
        let server = try LocalServer { _, _ in .init(body: summary) }
        let state = makeState()
        state.updateSettings {
            $0.menuBarDisplayMode = .pinnedSummary
            $0.pinnedPollSeconds = 2
            $0.backgroundPollSeconds = 60
        }
        let old = NodeConfig(name: "old", connection: try await server.start(), isPinnedInMenuBar: true)
        try state.upsertNode(old, token: nil)
        try await waitUntil { await server.counts["/v1/summary"] == 1 }

        let new = NodeConfig(
            name: "new", connection: .direct(baseURL: "http://127.0.0.1:1", allowInsecureTLS: false),
            isPinnedInMenuBar: true
        )
        try state.upsertNode(new, token: nil)
        // Its monitor starts over with one request, and then waits for the background interval.
        try await waitUntil { await server.counts["/v1/summary"] == 2 }
        try await Task.sleep(for: .seconds(2.5))
        #expect(await server.counts["/v1/summary"] == 2)

        state.deleteNode(id: new.id)
        try await waitUntil { await server.counts["/v1/summary"] == 4 }
        await state.shutdown()
        await server.stop()
    }

    @Test("The login setting follows what macOS reports")
    func launchAtLogin() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("NodePulse-\(UUID().uuidString)")
        var status = LoginItem.Status.disabled
        var failure: (any Error)?
        let item = LoginItem(status: { status }, setEnabled: { enabled in
            if let failure { throw failure }
            status = enabled ? .enabled : .disabled
        })
        let state = AppState(
            configStore: ConfigStore(baseDirectory: directory), tokenStore: MemoryTokenStore(), loginItem: item
        )
        failure = CocoaError(.featureUnsupported)
        state.setLaunchAtLogin(true)
        #expect(!state.settings.launchAtLogin)
        #expect(state.loginItemMessage != nil)

        failure = nil
        state.setLaunchAtLogin(true)
        #expect(state.settings.launchAtLogin)
        #expect(state.loginItemMessage == nil)

        status = .needsApproval
        state.syncLaunchAtLogin()
        #expect(!state.settings.launchAtLogin)
    }
}
