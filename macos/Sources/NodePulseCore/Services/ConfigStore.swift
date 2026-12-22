import Foundation

public final class ConfigStore: Sendable {
    private let baseDirectory: URL

    public init(baseDirectory: URL? = nil) {
        if let dir = baseDirectory {
            self.baseDirectory = dir
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            self.baseDirectory = appSupport.appendingPathComponent("NodePulse", isDirectory: true)
        }
    }

    private var nodesURL: URL {
        baseDirectory.appendingPathComponent("nodes.json")
    }

    private var settingsURL: URL {
        baseDirectory.appendingPathComponent("settings.json")
    }

    public func loadNodes() -> [NodeConfig] {
        guard let data = try? Data(contentsOf: nodesURL) else {
            return []
        }
        return (try? JSONDecoder().decode([NodeConfig].self, from: data)) ?? []
    }

    public func saveNodes(_ nodes: [NodeConfig]) {
        ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(nodes) {
            try? data.write(to: nodesURL, options: .atomic)
        }
    }

    public func loadSettings() -> AppSettings {
        guard let data = try? Data(contentsOf: settingsURL) else {
            return AppSettings()
        }
        return (try? JSONDecoder().decode(AppSettings.self, from: data)) ?? AppSettings()
    }

    public func saveSettings(_ settings: AppSettings) {
        ensureDirectory()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(settings) {
            try? data.write(to: settingsURL, options: .atomic)
        }
    }

    private func ensureDirectory() {
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
    }
}
