import Foundation

public enum TailscaleDiscoveryError: Error, LocalizedError, Sendable {
    case cliNotFound
    case commandFailed(String)
    case timedOut

    public var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return String(localized: "未检测到本机 Tailscale CLI（请先安装并登录 Tailscale）")
        case .commandFailed(let msg):
            return String(localized: "读取 Tailscale 状态失败：\(msg)")
        case .timedOut:
            return String(localized: "Tailscale 没有响应，请确认它正在运行后重试")
        }
    }
}

public enum TailscaleDiscovery {
    private static let candidateCLIPaths = [
        "/usr/local/bin/tailscale",
        "/opt/homebrew/bin/tailscale",
        "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    ]

    public static func locateCLI() -> String? {
        candidateCLIPaths.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    public static func discoverPeers() async throws -> [TailscalePeer] {
        guard let cliPath = locateCLI() else {
            throw TailscaleDiscoveryError.cliNotFound
        }

        return try await readPeers(cli: URL(fileURLWithPath: cliPath))
    }

    static func readPeers(cli: URL, timeout: Duration = .seconds(10)) async throws -> [TailscalePeer] {
        let process = Process()
        process.executableURL = cli
        process.arguments = ["status", "--json"]
        // The program inside Tailscale.app acts as the app and never answers without this, unless it is
        // started from a shell.
        process.environment = ProcessInfo.processInfo.environment
            .merging(["TAILSCALE_BE_CLI": "1"]) { _, new in new }

        let stdout = ProcessOutput()
        let stderr = ProcessOutput(maxBytes: 4096)
        process.standardOutput = stdout.pipe
        process.standardError = stderr.pipe
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        let deadline = ContinuousClock.now + timeout
        while process.isRunning {
            guard ContinuousClock.now < deadline else { throw TailscaleDiscoveryError.timedOut }
            try await Task.sleep(for: .milliseconds(50))
        }

        guard process.terminationStatus == 0 else {
            let message = await stderr.finalText()
            throw TailscaleDiscoveryError.commandFailed(message.isEmpty ? "exit \(process.terminationStatus)" : message)
        }
        return try TailscaleStatusParser.parse(data: await stdout.finalData())
    }
}
