import Foundation
@testable import NodePulseCore
import Synchronization
import Testing

/// Stands in for ssh: opens the forwarded port after a delay, and never for the host "silent".
/// The host "noisy" first writes more errors than a pipe holds, and "refused" fails at once.
/// Appends its process ID to the file next to it with the extension "pids", and its arguments to "args".
func makeFakeSSH() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("fake-ssh-\(UUID().uuidString)")
    try """
    #!/bin/zsh
    echo $$ >> $0.pids
    echo "$@" >> $0.args
    for arg; do case $arg in 127.0.0.1:*:127.0.0.1:*) port=${${arg#*:}%%:*};; esac; done
    [[ ${@[-1]} == silent ]] && exec /bin/sleep 30
    [[ ${@[-1]} == refused ]] && { echo "Connection refused" >&2; exit 255; }
    [[ ${@[-1]} == noisy ]] && repeat 3000 echo "channel 2: open failed: connect failed: Connection refused" >&2
    /bin/sleep 0.5
    exec /usr/bin/nc -lk 127.0.0.1 $port
    """.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

func fakeSSHProcessIDs(_ ssh: URL) -> [pid_t] {
    let text = try? String(contentsOf: ssh.appendingPathExtension("pids"), encoding: .utf8)
    return (text ?? "").split(separator: "\n").compactMap { pid_t($0) }
}

func removeFakeSSH(_ ssh: URL) {
    try? FileManager.default.removeItem(at: ssh)
    try? FileManager.default.removeItem(at: ssh.appendingPathExtension("pids"))
    try? FileManager.default.removeItem(at: ssh.appendingPathExtension("args"))
}

@Suite("SSH Tunnel Manager")
struct SSHTunnelManagerTests {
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
        defer { removeFakeSSH(ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh)
        let id = UUID()

        async let first = manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199)
        try await Task.sleep(for: .milliseconds(100))
        let second = try await manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199)
        #expect(try isListening(second))
        #expect(try await first == second)
        await manager.stopAll()
    }

    @Test("A port offered again before its tunnel has opened it is not used twice")
    func distinctPorts() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let offers = Mutex<[UInt16]>([47311, 47311, 47312])
        let manager = SSHTunnelManager(sshExecutable: ssh, findFreePort: { offers.withLock { $0.removeFirst() } })
        async let first = manager.ensureTunnel(nodeID: UUID(), sshHost: "a", remotePort: 9199)
        async let second = manager.ensureTunnel(nodeID: UUID(), sshHost: "b", remotePort: 9199)
        #expect(try await Set([first.port, second.port]) == [47311, 47312])
        await manager.stopAll()
    }

    @Test("A tunnel does not share a connection that would outlive it")
    func noConnectionSharing() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh)
        _ = try await manager.ensureTunnel(nodeID: UUID(), sshHost: "host", remotePort: 9199)
        let arguments = try String(contentsOf: ssh.appendingPathExtension("args"), encoding: .utf8)
        #expect(arguments.contains("-o ControlMaster=no -o ControlPath=none"))
        await manager.stopAll()
    }

    @Test("Replacing a tunnel during startup keeps the new one tracked")
    func replacedDuringStartup() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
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
        defer { removeFakeSSH(ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh, startupLimit: .seconds(3))
        await #expect(throws: SSHTunnelError.self) {
            try await manager.ensureTunnel(nodeID: UUID(), sshHost: "silent", remotePort: 9199)
        }
        try await Task.sleep(for: .milliseconds(200))
        let pid = try #require(fakeSSHProcessIDs(ssh).first)
        #expect(kill(pid, 0) != 0)
    }

    @Test("A slow connection survives a caller's timeout and serves a later call")
    func slowConnection() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh, waitTimeout: .milliseconds(200))
        let id = UUID()
        await #expect(throws: SSHTunnelError.self) {
            try await manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199)
        }
        try await Task.sleep(for: .seconds(1))
        let url = try await manager.ensureTunnel(nodeID: id, sshHost: "host", remotePort: 9199)
        #expect(try isListening(url))
        #expect(fakeSSHProcessIDs(ssh).count == 1)
        await manager.stopAll()
    }

    @Test("Error output that fills the pipe does not block ssh")
    func noisyErrorOutput() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh, waitTimeout: .seconds(5))
        let url = try await manager.ensureTunnel(nodeID: UUID(), sshHost: "noisy", remotePort: 9199)
        #expect(try isListening(url))
        await manager.stopAll()
    }

    @Test("The error of a failed ssh is reported")
    func reportsError() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh)
        do {
            _ = try await manager.ensureTunnel(nodeID: UUID(), sshHost: "refused", remotePort: 9199)
            Issue.record("expected startupFailed")
        } catch SSHTunnelError.startupFailed(let detail) {
            #expect(detail == "Connection refused")
        }
    }

    @Test("Cancelling a caller ends its wait at once")
    func cancelledCaller() async throws {
        let ssh = try makeFakeSSH()
        defer { removeFakeSSH(ssh) }
        let manager = SSHTunnelManager(sshExecutable: ssh)
        let caller = Task { try await manager.ensureTunnel(nodeID: UUID(), sshHost: "silent", remotePort: 9199) }
        try await Task.sleep(for: .milliseconds(100))
        let start = ContinuousClock.now
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(ContinuousClock.now - start < .seconds(2))
        await manager.stopAll()
    }
}
