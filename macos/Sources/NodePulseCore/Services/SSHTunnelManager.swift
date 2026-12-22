import Darwin
import Foundation

public enum SSHTunnelError: Error, LocalizedError, Sendable {
    case invalidTarget(String)
    case noFreeLocalPort
    case startupFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidTarget(let target):
            return "无效的 SSH 目标主机：\(target)"
        case .noFreeLocalPort:
            return "无法分配本地转发端口"
        case .startupFailed(let detail):
            return "SSH 隧道建立失败：\(detail)"
        }
    }
}

/// Manages local `ssh -N -L` forwarding processes for non-Tailscale remote agents.
public actor SSHTunnelManager {
    private struct ActiveTunnel {
        let sshHost: String
        let remotePort: Int
        let localPort: UInt16
        let process: Process
    }

    private var tunnels: [UUID: ActiveTunnel] = [:]

    public init() {}

    public func ensureTunnel(nodeID: UUID, sshHost: String, remotePort: Int) async throws -> URL {
        let trimmedHost = sshHost.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHost.isEmpty, QuickActionRunner.isSafeSSHTarget(trimmedHost) else {
            throw SSHTunnelError.invalidTarget(sshHost)
        }

        if let existing = tunnels[nodeID],
           existing.sshHost == trimmedHost,
           existing.remotePort == remotePort,
           existing.process.isRunning {
            return URL(string: "http://127.0.0.1:\(existing.localPort)")!
        }

        stopTunnel(nodeID: nodeID)

        guard let localPort = findFreeLoopbackPort() else {
            throw SSHTunnelError.noFreeLocalPort
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var args: [String] = [
            "-N",
            "-o", "BatchMode=yes",
            "-o", "ExitOnForwardFailure=yes",
            "-o", "ConnectTimeout=8",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-L", "127.0.0.1:\(localPort):127.0.0.1:\(remotePort)"
        ]
        args.append(contentsOf: QuickActionRunner.parseSSHArguments(trimmedHost))
        process.arguments = args

        let stderrPipe = Pipe()
        process.standardOutput = Pipe()
        process.standardError = stderrPipe

        do {
            try process.run()
        } catch {
            throw SSHTunnelError.startupFailed(error.localizedDescription)
        }

        tunnels[nodeID] = ActiveTunnel(
            sshHost: trimmedHost,
            remotePort: remotePort,
            localPort: localPort,
            process: process
        )

        // Wait briefly for the local forwarding socket to open (up to ~3 seconds).
        for _ in 0..<30 {
            if !process.isRunning {
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let errText = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "ssh exited"
                tunnels.removeValue(forKey: nodeID)
                throw SSHTunnelError.startupFailed(errText)
            }
            if isLocalPortListening(port: localPort) {
                return URL(string: "http://127.0.0.1:\(localPort)")!
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        return URL(string: "http://127.0.0.1:\(localPort)")!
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

    private func findFreeLoopbackPort() -> UInt16? {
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
