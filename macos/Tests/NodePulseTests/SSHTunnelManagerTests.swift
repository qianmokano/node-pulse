import Foundation
import NodePulseCore
import Testing

@Suite("SSH Tunnel Manager")
struct SSHTunnelManagerTests {
    /// Stands in for ssh: opens the forwarded port after a delay, and never for the host "silent".
    private func makeFakeSSH() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-ssh-\(UUID().uuidString)")
        try """
        #!/bin/zsh
        for arg; do case $arg in 127.0.0.1:*:127.0.0.1:*) port=${${arg#*:}%%:*};; esac; done
        [[ ${@[-1]} == silent ]] && exec /bin/sleep 30
        /bin/sleep 0.5
        exec /usr/bin/nc -lk 127.0.0.1 $port
        """.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func isListening(_ url: URL) throws -> Bool {
        let nc = Process()
        nc.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        nc.arguments = ["-z", "127.0.0.1", String(try #require(url.port))]
        nc.standardError = FileHandle.nullDevice
        try nc.run()
        nc.waitUntilExit()
        return nc.terminationStatus == 0
    }

    @Test("Overlapping callers share one tunnel and all wait until it is ready")
    func sharedStartup() async throws {
        let ssh = try makeFakeSSH()
        defer { try? FileManager.default.removeItem(at: ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh)
        let id = UUID()

        async let first = manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199)
        try await Task.sleep(for: .milliseconds(100))
        let second = try await manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199)
        #expect(try isListening(second))
        #expect(try await first == second)
        await manager.stopAll()
    }

    @Test("Replacing a tunnel during startup keeps the new one tracked")
    func replacedDuringStartup() async throws {
        let ssh = try makeFakeSSH()
        defer { try? FileManager.default.removeItem(at: ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh)
        let id = UUID()

        let old = Task { try await manager.ensureTunnel(nodeID: id, sshHost: "silent", remotePort: 9199) }
        try await Task.sleep(for: .milliseconds(100))
        let new = try await manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199)
        await #expect(throws: SSHTunnelError.self) { try await old.value }
        #expect(try await manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199) == new)
        await manager.stopAll()
    }

    @Test("A tunnel that never opens its port fails instead of returning a dead address")
    func startupTimeout() async throws {
        let ssh = try makeFakeSSH()
        defer { try? FileManager.default.removeItem(at: ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh, startupTimeout: .milliseconds(300))
        await #expect(throws: SSHTunnelError.self) {
            try await manager.ensureTunnel(nodeID: UUID(), sshHost: "silent", remotePort: 9199)
        }
    }
}
