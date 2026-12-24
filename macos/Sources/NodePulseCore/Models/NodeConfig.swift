import Foundation

public enum ConnectionMode: Codable, Sendable, Equatable, Hashable {
    case tailscale(host: String, port: Int)
    case direct(baseURL: String, allowInsecureTLS: Bool)
    case sshTunnel(sshHost: String, remotePort: Int)

    public var badgeLabel: String {
        switch self {
        case .tailscale: return "TS"
        case .direct: return "LAN"
        case .sshTunnel: return "SSH"
        }
    }

    public var displayAddress: String {
        switch self {
        case .tailscale(let host, let port):
            return port == 9199 ? host : "\(host):\(port)"
        case .direct(let baseURL, _):
            return baseURL
        case .sshTunnel(let sshHost, let remotePort):
            return "ssh://\(sshHost) → :\(remotePort)"
        }
    }

    public var copyableAddress: String {
        switch self {
        case .tailscale(let host, _):
            return host
        case .direct(let baseURL, _):
            // Uses the resolved URL because an address without a scheme does not parse on its own.
            return resolvedDirectBaseURL()?.host ?? baseURL
        case .sshTunnel(let sshHost, _):
            return sshHost
        }
    }

    public func resolvedDirectBaseURL() -> URL? {
        switch self {
        case .tailscale(let host, let port):
            let clean = host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { return nil }
            if clean.contains(":") && !clean.hasPrefix("[") {
                return URL(string: "http://[\(clean)]:\(port)")
            }
            return URL(string: "http://\(clean):\(port)")
        case .direct(let baseURL, _):
            let clean = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let schemeEnd = clean.range(of: "://") else {
                return URL(string: "http://\(clean)")
            }
            guard ["http", "https"].contains(clean[..<schemeEnd.lowerBound].lowercased()) else { return nil }
            return URL(string: clean)
        case .sshTunnel:
            return nil
        }
    }

    /// Whether the address could work at all, without connecting to it.
    public var hasValidAddress: Bool {
        if case .sshTunnel(let sshHost, _) = self {
            return QuickActionRunner.isSafeSSHTarget(sshHost)
        }
        return resolvedDirectBaseURL()?.host?.isEmpty == false
    }

    public var usesSSHTunnel: Bool {
        if case .sshTunnel = self { return true }
        return false
    }

    public var allowsInsecureTLS: Bool {
        if case .direct(_, let allow) = self {
            return allow
        }
        return false
    }
}

public enum TerminalApp: String, Codable, Sendable, CaseIterable, Identifiable {
    case system = "system"
    case iTerm2 = "iTerm2"
    case terminal = "Terminal"
    case otty = "Otty"
    case ghostty = "Ghostty"
    case warp = "Warp"
    case wezterm = "WezTerm"

    public var id: String { rawValue }

    public var title: String {
        self == .system ? String(localized: "跟随系统默认") : rawValue
    }

    /// Nil for `.system`, which stands for whichever app the user made the default.
    public var bundleIdentifier: String? {
        switch self {
        case .system: return nil
        case .iTerm2: return "com.googlecode.iterm2"
        case .terminal: return "com.apple.Terminal"
        case .otty: return "io.appmakes.otty"
        case .ghostty: return "com.mitchellh.ghostty"
        case .warp: return "dev.warp.Warp-Stable"
        case .wezterm: return "com.github.wez.wezterm"
        }
    }

    /// Warp has no way to run a command from outside, so SSH only copies the command and opens the app.
    public var canRunCommands: Bool {
        self != .warp
    }

    public init?(bundleIdentifier: String) {
        let match = Self.allCases.first {
            $0.bundleIdentifier?.caseInsensitiveCompare(bundleIdentifier) == .orderedSame
        }
        guard let match else { return nil }
        self = match
    }
}

public enum MenuBarDisplayMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case minimal = "minimal"
    case pinnedSummary = "pinnedSummary"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .minimal: return String(localized: "极简图标 + 状态点")
        case .pinnedSummary: return String(localized: "置顶单机实时摘要")
        }
    }
}

public struct NodeConfig: Codable, Sendable, Identifiable, Equatable {
    public let id: UUID
    public var name: String
    public var connection: ConnectionMode
    public var sshTarget: String
    public var customURL: String?
    public var isPinnedInMenuBar: Bool
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        connection: ConnectionMode,
        sshTarget: String = "",
        customURL: String? = nil,
        isPinnedInMenuBar: Bool = false,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.connection = connection
        self.sshTarget = sshTarget
        self.customURL = customURL
        self.isPinnedInMenuBar = isPinnedInMenuBar
        self.isEnabled = isEnabled
    }

    /// Nil unless `text` is a port number.
    public static func parsePort(_ text: String) -> Int? {
        guard let port = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(port) else { return nil }
        return port
    }

    public var effectiveSSHTarget: String {
        let trimmed = sshTarget.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        return connection.copyableAddress
    }
}

public struct AppSettings: Codable, Sendable, Equatable {
    public var terminalApp: TerminalApp
    public var menuBarDisplayMode: MenuBarDisplayMode
    public var backgroundPollSeconds: Double
    public var pinnedPollSeconds: Double
    public var activeStreamSeconds: Int
    public var alertsEnabled: Bool
    public var cpuAlertThreshold: Double
    public var diskAlertThreshold: Double
    public var launchAtLogin: Bool

    public init(
        terminalApp: TerminalApp = .system,
        menuBarDisplayMode: MenuBarDisplayMode = .minimal,
        backgroundPollSeconds: Double = 20,
        pinnedPollSeconds: Double = 5,
        activeStreamSeconds: Int = 2,
        alertsEnabled: Bool = true,
        cpuAlertThreshold: Double = 90,
        diskAlertThreshold: Double = 90,
        launchAtLogin: Bool = false
    ) {
        self.terminalApp = terminalApp
        self.menuBarDisplayMode = menuBarDisplayMode
        self.backgroundPollSeconds = backgroundPollSeconds
        self.pinnedPollSeconds = pinnedPollSeconds
        self.activeStreamSeconds = activeStreamSeconds
        self.alertsEnabled = alertsEnabled
        self.cpuAlertThreshold = cpuAlertThreshold
        self.diskAlertThreshold = diskAlertThreshold
        self.launchAtLogin = launchAtLogin
    }
}

extension AppSettings {
    /// A missing or unknown value, from an older or newer version of the app, must not reset the others.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, default fallback: T) -> T {
            (try? container.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let defaults = AppSettings()
        self.init(
            terminalApp: value(.terminalApp, default: defaults.terminalApp),
            menuBarDisplayMode: value(.menuBarDisplayMode, default: defaults.menuBarDisplayMode),
            backgroundPollSeconds: value(.backgroundPollSeconds, default: defaults.backgroundPollSeconds),
            pinnedPollSeconds: value(.pinnedPollSeconds, default: defaults.pinnedPollSeconds),
            activeStreamSeconds: value(.activeStreamSeconds, default: defaults.activeStreamSeconds),
            alertsEnabled: value(.alertsEnabled, default: defaults.alertsEnabled),
            cpuAlertThreshold: value(.cpuAlertThreshold, default: defaults.cpuAlertThreshold),
            diskAlertThreshold: value(.diskAlertThreshold, default: defaults.diskAlertThreshold),
            launchAtLogin: value(.launchAtLogin, default: defaults.launchAtLogin)
        )
    }
}

/// Why a node is offline, and which kind of fix it needs.
public struct OfflineReason: Sendable, Equatable {
    public enum Kind: Sendable, Equatable {
        case token
        case address
        case other
    }

    public let kind: Kind
    public let message: String

    public init(kind: Kind = .other, message: String) {
        self.kind = kind
        self.message = message
    }

    /// The agent answers, but its values no longer change.
    public static let frozenData = OfflineReason(message: String(localized: "Agent 有响应，但数据已停止更新，请重启或升级 Agent"))

    public init(error: any Error) {
        let kind: Kind = switch error {
        case NodeClientError.missingToken, NodeClientError.unauthorized: .token
        case NodeClientError.invalidEndpoint, NodeClientError.insecurePublicHTTP,
             SSHTunnelError.invalidTarget: .address
        default: .other
        }
        self.init(kind: kind, message: error.localizedDescription)
    }
}

public enum NodeConnectionStatus: Sendable, Equatable {
    case idle
    case connecting
    case online
    case offline(OfflineReason)

    public var isOnline: Bool {
        if case .online = self { return true }
        return false
    }
}

public struct NodeRuntimeState: Sendable, Equatable {
    public var status: NodeConnectionStatus = .idle
    public var rttMs: Int?
    public var snapshot: TelemetrySnapshot?
    public var summary: SummaryResponse?
    public var history: [HistoryPoint] = []
    /// When the agent last sent values newer than the ones before.
    public var lastUpdated: Date?
    /// The agent's own time of the latest values. Only compared for change, as its clock can be wrong.
    private var dataTimestamp: String?
    /// Background polls refresh only the summary, so the snapshot can be older than `lastUpdated`.
    public var snapshotUpdated: Date?

    /// Agents collect at least once a minute, so identical answers for this long mean it is stuck.
    static let frozenAfterSeconds: TimeInterval = 120

    public init() {}

    /// Records an answer from the agent. Repeated old values do not count as an update, and eventually
    /// mean the node is not really being monitored.
    public mutating func recordData(timestamp: String, now: Date = Date()) {
        if timestamp != dataTimestamp || lastUpdated == nil {
            dataTimestamp = timestamp
            lastUpdated = now
        }
        let age = now.timeIntervalSince(lastUpdated ?? now)
        status = age >= Self.frozenAfterSeconds ? .offline(.frozenData) : .online
    }

    /// Every update writes `summary`, while `snapshot` stops changing once the panel closes.
    public var effectiveSummary: SummaryResponse? {
        summary ?? snapshot?.toSummary()
    }

    public var offlineReason: OfflineReason? {
        if case .offline(let reason) = status { return reason }
        return nil
    }

    /// Whether the snapshot is too old to show as live. Agents collect at least once a minute,
    /// so a longer gap means the panel was closed or the stream has stalled.
    public func isSnapshotOutdated(now: Date = Date()) -> Bool {
        guard snapshot != nil, let snapshotUpdated else { return false }
        return now.timeIntervalSince(snapshotUpdated) >= 90
    }

    /// 1-minute load relative to the core count; nil until a snapshot has reported the cores.
    public var loadPercent: Double? {
        guard let load = effectiveSummary?.load1,
              let cores = snapshot?.host.cpuCoresLogical, cores > 0 else { return nil }
        return load / Double(cores) * 100
    }
}
