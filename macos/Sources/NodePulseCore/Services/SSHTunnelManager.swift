import Darwin
import Foundation

public enum SSHTunnelError: Error, LocalizedError, Sendable {
    case invalidTarget(String)
    case noFreeLocalPort
    case startupFailed(String)
    case stillConnecting

    public var errorDescription: String? {
        switch self {
        case .invalidTarget(let target):
            return String(localized: "无效的 SSH 目标主机：\(target)")
        case .noFreeLocalPort:
            return String(localized: "无法分配本地转发端口")
        case .startupFailed(let detail):
            return String(localized: "SSH 隧道建立失败：\(detail)")
        case .stillConnecting:
            return String(localized: "SSH 连接较慢，仍在尝试")
        }
    }
}

/// Manages local `ssh -N -L` forwarding processes for non-Tailscale remote agents.
public actor SSHTunnelManager {
    /// Shared by every caller waiting for the same ssh process.
    private final class ActiveTunnel {
        let sshHost: String
        let remotePort: Int
        let localPort: UInt16
        let process: Process
        let errorOutput: ProcessOutput
        let startedAt = SuspendingClock.now
        var isReady = false
        /// Set when the tunnel was ended here, so ssh itself reported nothing.
        var failure: String?

        init(sshHost: String, remotePort: Int, localPort: UInt16, process: Process, errorOutput: ProcessOutput) {
            self.sshHost = sshHost
            self.remotePort = remotePort
            self.localPort = localPort
            self.process = process
            self.errorOutput = errorOutput
        }

        var url: URL { URL(string: "http://127.0.0.1:\(localPort)")! }
    }

    private var tunnels: [UUID: ActiveTunnel] = [:]

    private let sshExecutable: URL
    private let waitTimeout: Duration
    private let startupLimit: Duration
    private let findFreePort: @Sendable () -> UInt16?

    /// A caller gives up after `waitTimeout`, but ssh keeps connecting so that a later call can use it.
    /// `ConnectTimeout` applies to each address and jump host, so slow hosts can need longer than one wait.
    /// `startupLimit` ends an ssh process that hangs, since `ConnectTimeout` does not cover authentication.
    public init(
        sshExecutable: URL = URL(fileURLWithPath: "/usr/bin/ssh"),
        waitTimeout: Duration = .seconds(20),
        startupLimit: Duration = .seconds(90)
    ) {
        self.init(
            sshExecutable: sshExecutable,
            waitTimeout: waitTimeout,
            startupLimit: startupLimit,
            findFreePort: Self.findFreeLoopbackPort
        )
    }

    init(
        sshExecutable: URL,
        waitTimeout: Duration = .seconds(20),
        startupLimit: Duration = .seconds(90),
        findFreePort: @escaping @Sendable () -> UInt16?
    ) {
        self.findFreePort = findFreePort
        self.sshExecutable = sshExecutable
        self.waitTimeout = waitTimeout
        self.startupLimit = startupLimit
    }

    public func ensureTunnel(nodeID: UUID, sshHost: String, remotePort: Int) async throws -> URL {
        let trimmedHost = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, QuickActionRunner.isSafeSSHTarget(trimmedHost) else {
            throw SSHTunnelError.invalidTarget(sshHost)
        }

        if let existing = tunnels[nodeID],
           existing.sshHost == trimmedHost,
           existing.remotePort == remotePort,
           existing.process.isRunning {
            try await waitUntilReady(existing, nodeID: nodeID)
            return existing.url
        }

        // A cancelled request must not start a tunnel for an address that was just edited away.
        try Task.checkCancellation()
        stopTunnel(nodeID: nodeID)

        guard let localPort = unusedPort() else {
            throw SSHTunnelError.noFreeLocalPort
        }

        let process = Process()
        process.executableURL = sshExecutable
        var args: [String] = [
            "-N",
            "-o", "BatchMode=yes",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            // With connection sharing from the user's configuration, the forward would belong to a
            // master process that is not tracked here and outlives this one.
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-L", "127.0.0.1:\(localPort):127.0.0.1:\(remotePort)"
        ]
        args.append(contentsOf: QuickActionRunner.parseSSHArguments(trimmedHost))
        process.arguments = args

        // ssh reports every failed forward here for as long as it runs.
        let errorOutput = ProcessOutput(maxBytes: 4096)
        process.standardOutput = FileHandle.nullDevice
        process.standardError = errorOutput.pipe

        do {
            try process.run()
        } catch {
            throw SSHTunnelError.startupFailed(error.localizedDescription)
        }

        let tunnel = ActiveTunnel(
            sshHost: trimmedHost,
            remotePort: remotePort,
            localPort: localPort,
            process: process,
            errorOutput: errorOutput
        )
        tunnels[nodeID] = tunnel
        try await waitUntilReady(tunnel, nodeID: nodeID)
        return tunnel.url
    }

    private func waitUntilReady(_ tunnel: ActiveTunnel, nodeID: UUID) async throws {
        // This clock stops while the Mac sleeps, so waking up does not look like a timeout.
        let deadline = SuspendingClock.now + waitTimeout
        while true {
            if !tunnel.process.isRunning {
                forget(tunnel, nodeID: nodeID)
                throw SSHTunnelError.startupFailed(await failureText(of: tunnel))
            }
            if tunnel.isReady { return }
            if isLocalPortListening(port: tunnel.localPort) {
                tunnel.isReady = true
                return
            }
            if SuspendingClock.now >= tunnel.startedAt + startupLimit {
                forget(tunnel, nodeID: nodeID)
                tunnel.failure = String(localized: "连接超时")
                tunnel.process.terminate()
                throw SSHTunnelError.startupFailed(String(localized: "连接超时"))
            }
            if SuspendingClock.now >= deadline {
                throw SSHTunnelError.stillConnecting
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private func failureText(of tunnel: ActiveTunnel) async -> String {
        if let failure = tunnel.failure { return failure }
        let text = await tunnel.errorOutput.finalText()
        return text.isEmpty ? String(localized: "ssh 已退出") : text
    }

    /// The node may already have a newer tunnel, which must stay tracked.
    private func forget(_ tunnel: ActiveTunnel, nodeID: UUID) {
        guard tunnels[nodeID] === tunnel else { return }
        tunnels.removeValue(forKey: nodeID)
    }

    public func stopTunnel(nodeID: UUID) {
        guard let active = tunnels.removeValue(forKey: nodeID) else { return }
        if active.process.isRunning {
            active.process.terminate()
        }
    }

    public func stopAll() {
        let all = tunnels.values
        tunnels.removeAll()
        for active in all where active.process.isRunning {
            active.process.terminate()
        }
    }

    /// A port stays free until its ssh has connected, so the system can offer it again meanwhile. Sharing it
    /// would send the token of one node to another.
    private func unusedPort() -> UInt16? {
        let used = Set(tunnels.values.map(\.localPort))
        for _ in 0..<20 {
            guard let port = findFreePort() else { return nil }
            if !used.contains(port) { return port }
        }
        return nil
    }

    private static func findFreeLoopbackPort() -> UInt16? {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else { return nil }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.getsockname(fd, sa, &len)
            }
        }
        guard nameResult == 0 else { return nil }
        return UInt16(bigEndian: boundAddr.sin_port)
    }

    private func isLocalPortListening(port: UInt16) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let res = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return res == 0
    }
}
