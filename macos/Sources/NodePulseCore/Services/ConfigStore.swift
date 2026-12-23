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
        loadNodesKeepingInvalidFile().nodes
    }

    /// `invalidFile` is where a node file that could not be read was moved, so that the next save does
    /// not overwrite it.
    public func loadNodesKeepingInvalidFile() -> (nodes: [NodeConfig], invalidFile: URL?) {
        let (nodes, invalidFile) = load([NodeConfig].self, from: nodesURL)
        return (nodes ?? [], invalidFile)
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
        load(AppSettings.self, from: settingsURL).value ?? AppSettings()
    }

    private func load<T: Decodable>(_ type: T.Type, from url: URL) -> (value: T?, invalidFile: URL?) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (nil, nil) }
        do {
            return (try JSONDecoder().decode(type, from: Data(contentsOf: url)), nil)
        } catch {
            let name = url.deletingPathExtension().lastPathComponent
            let backup = url.deletingLastPathComponent()
                .appendingPathComponent("\(name).invalid-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: url, to: backup)
            return (nil, backup)
        }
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
