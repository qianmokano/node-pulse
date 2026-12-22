import Foundation

public enum TailscaleDiscoveryError: Error, LocalizedError, Sendable {
    case cliNotFound
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .cliNotFound:
            return "未检测到本机 Tailscale CLI（请先安装并登录 Tailscale）"
        case .commandFailed(let msg):
            return "读取 Tailscale 状态失败：\(msg)"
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

        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: cliPath)
            process.arguments = ["status", "--json"]

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            try process.run()
            let outData = stdout.fileHandleForReading.readDataToEndOfFile()
            let errData = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard process.terminationStatus == 0 else {
                let errMsg = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "exit \(process.terminationStatus)"
                throw TailscaleDiscoveryError.commandFailed(errMsg)
            }

            return try TailscaleStatusParser.parse(data: outData)
        }.value
    }
}
