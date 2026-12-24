import Foundation

public enum NodeClientError: Error, LocalizedError, Sendable {
    case invalidEndpoint
    case insecurePublicHTTP(String)
    case missingToken
    case unauthorized
    case httpStatus(Int)
    case noStreamData
    case incompatibleData

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return String(localized: "节点地址无效")
        case .insecurePublicHTTP(let host):
            return String(localized: "已拒绝向 \(host) 明文发送 Token，请改用 https://、内网 IP 或 SSH 隧道")
        case .missingToken: return String(localized: "未配置访问 Token")
        case .unauthorized: return String(localized: "Token 验证失败（401）")
        case .httpStatus(let code): return "HTTP \(code)"
        case .noStreamData: return String(localized: "连接已关闭，未收到节点数据")
        case .incompatibleData: return String(localized: "无法识别节点数据，请检查地址，并将 App 和 Agent 升级到最新版本")
        }
    }
}

public enum NodeStreamMessage: Sendable {
    case bootstrap(BootstrapEvent, rttMs: Int)
    case snapshot(TelemetrySnapshot)
}

private final class InsecureTLSDelegate: NSObject, URLSessionDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge
    ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.performDefaultHandling, nil)
    }
}

public actor NodeStreamClient {
    /// For plain HTTP and private hosts. A proxy would see the token of plain HTTP requests, and may not
    /// reach private addresses at all.
    private let directSessions: Sessions
    /// For public HTTPS hosts, which may only be reachable through the system's proxy.
    private let systemProxySessions: Sessions
    private let tunnelManager: SSHTunnelManager

    public init(tunnelManager: SSHTunnelManager = SSHTunnelManager()) {
        self.tunnelManager = tunnelManager

        self.directSessions = Sessions(usesSystemProxy: false)
        self.systemProxySessions = Sessions(usesSystemProxy: true)
    }

    private struct Sessions {
        let standard: URLSession
        let insecure: URLSession

        init(usesSystemProxy: Bool) {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 8
            configuration.timeoutIntervalForResource = 0
            // Nil follows the system settings, while an empty dictionary means no proxy.
            configuration.connectionProxyDictionary = usesSystemProxy ? nil : [:]
            standard = URLSession(configuration: configuration)
            insecure = URLSession(configuration: configuration, delegate: InsecureTLSDelegate(), delegateQueue: nil)
        }
    }

    static func usesSystemProxy(for url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && !PrivateNetwork.isPrivateHost(url.host ?? "")
    }

    public func stopAllTunnels() async {
        await tunnelManager.stopAll()
    }

    public func stopTunnel(for nodeID: UUID) async {
        await tunnelManager.stopTunnel(nodeID: nodeID)
    }

    private func resolveBaseURL(for node: NodeConfig) async throws -> URL {
        switch node.connection {
        case .sshTunnel(let sshHost, let remotePort):
            return try await tunnelManager.ensureTunnel(
                nodeID: node.id,
                sshHost: sshHost,
                remotePort: remotePort
            )
        default:
            guard let url = node.connection.resolvedDirectBaseURL() else {
                throw NodeClientError.invalidEndpoint
            }
            // ATS is disabled app-wide (agents speak plain HTTP on private networks),
            // so keep the Bearer token off public cleartext connections here.
            if url.scheme?.lowercased() != "https" {
                let host = url.host ?? ""
                guard PrivateNetwork.isPrivateHost(host) else {
                    throw NodeClientError.insecurePublicHTTP(host)
                }
            }
            return url
        }
    }

    private func session(for node: NodeConfig, url: URL) -> URLSession {
        let sessions = Self.usesSystemProxy(for: url) ? systemProxySessions : directSessions
        return node.connection.allowsInsecureTLS ? sessions.insecure : sessions.standard
    }

    private static func decode<T: Decodable>(
        _ type: T.Type, from data: Data, version: (T) -> Int
    ) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data),
              version(value) == supportedSchemaVersion else {
            throw NodeClientError.incompatibleData
        }
        return value
    }

    public func fetchSummary(node: NodeConfig, token: String) async throws -> (SummaryResponse, Int) {
        guard !token.isEmpty else { throw NodeClientError.missingToken }
        let base = try await resolveBaseURL(for: node)
        let url = base.appendingPathComponent("v1/summary")

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let start = ContinuousClock.now
        let (data, response) = try await session(for: node, url: url).data(for: req)
        let elapsed = ContinuousClock.now - start
        let rttMs = max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))

        try validateHTTPResponse(response)
        let summary = try Self.decode(SummaryResponse.self, from: data) { $0.schemaVersion }
        return (summary, rttMs)
    }

    /// One-off connectivity check. Uses a throwaway node ID so it neither replaces the live
    /// tunnel of a saved node nor leaves its own ssh process behind.
    public func probe(node: NodeConfig, token: String) async throws -> (SummaryResponse, Int) {
        let temporary = NodeConfig(name: node.name, connection: node.connection)
        do {
            let result = try await fetchSummary(node: temporary, token: token)
            await tunnelManager.stopTunnel(nodeID: temporary.id)
            return result
        } catch {
            await tunnelManager.stopTunnel(nodeID: temporary.id)
            throw error
        }
    }

    public func fetchSnapshot(node: NodeConfig, token: String) async throws -> (TelemetrySnapshot, Int) {
        guard !token.isEmpty else { throw NodeClientError.missingToken }
        let base = try await resolveBaseURL(for: node)
        let url = base.appendingPathComponent("v1/snapshot")

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

        let start = ContinuousClock.now
        let (data, response) = try await session(for: node, url: url).data(for: req)
        let elapsed = ContinuousClock.now - start
        let rttMs = max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))

        try validateHTTPResponse(response)
        let snapshot = try Self.decode(TelemetrySnapshot.self, from: data) { $0.schemaVersion }
        return (snapshot, rttMs)
    }

    /// Throws `noStreamData` if the response ends without a valid event, such as a web page from a proxy,
    /// and `incompatibleData` for an event this app cannot read, since the stream would stay open silently.
    public func stream(
        node: NodeConfig,
        token: String,
        intervalSeconds: Int,
        onMessage: @Sendable (NodeStreamMessage) async -> Void
    ) async throws {
        guard !token.isEmpty else { throw NodeClientError.missingToken }
        let base = try await resolveBaseURL(for: node)
        var components = URLComponents(url: base.appendingPathComponent("v1/stream"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "interval", value: "\(max(1, intervalSeconds))s"),
            URLQueryItem(name: "history_points", value: "90")
        ]
        guard let url = components?.url else {
            throw NodeClientError.invalidEndpoint
        }

        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        req.timeoutInterval = 30

        let start = ContinuousClock.now
        let (bytes, response) = try await session(for: node, url: url).bytes(for: req)
        let elapsed = ContinuousClock.now - start
        let rttMs = max(1, Int(elapsed.components.seconds * 1000) + Int(elapsed.components.attoseconds / 1_000_000_000_000_000))
        try validateHTTPResponse(response)

        var parser = SSEParser()
        var receivedData = false

        for try await byte in bytes {
            if let event = parser.feed(byte: byte) {
                try Task.checkCancellation()
                let payload = Data(event.data.utf8)
                switch event.event {
                case "bootstrap":
                    let boot = try Self.decode(BootstrapEvent.self, from: payload) { $0.snapshot.schemaVersion }
                    receivedData = true
                    await onMessage(.bootstrap(boot, rttMs: rttMs))
                case "snapshot":
                    let snap = try Self.decode(TelemetrySnapshot.self, from: payload) { $0.schemaVersion }
                    receivedData = true
                    await onMessage(.snapshot(snap))
                default:
                    break
                }
            }
        }
        if !receivedData { throw NodeClientError.noStreamData }
    }

    private func validateHTTPResponse(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 401 {
            throw NodeClientError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            throw NodeClientError.httpStatus(http.statusCode)
        }
    }
}
