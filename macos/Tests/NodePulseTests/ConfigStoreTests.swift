import Foundation
import NodePulseCore
import Testing

@Suite("Config Store")
struct ConfigStoreTests {
    private func makeDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("NodePulse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("An unreadable node file is kept when new nodes are saved")
    func keepsInvalidFile() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let broken = Data("[{ broken".utf8)
        try broken.write(to: directory.appendingPathComponent("nodes.json"))
        let store = ConfigStore(baseDirectory: directory)

        let (nodes, invalidFile) = store.loadNodesKeepingInvalidFile()
        #expect(nodes.isEmpty)
        let node = NodeConfig(name: "n", connection: .tailscale(host: "100.64.0.2", port: 9199))
        try store.saveNodes([node])
        #expect(try Data(contentsOf: #require(invalidFile)) == broken)
        #expect(store.loadNodes() == [node])
    }

    @Test("A first launch without files is not an error")
    func firstLaunch() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (nodes, invalidFile) = ConfigStore(baseDirectory: directory).loadNodesKeepingInvalidFile()
        #expect(nodes.isEmpty)
        #expect(invalidFile == nil)
    }

    @Test("Missing and unknown settings fall back to defaults without resetting the others")
    func tolerantSettings() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data(#"{"terminalApp":"Otty","menuBarDisplayMode":"future","cpuAlertThreshold":70,"alertsEnabled":false}"#.utf8)
            .write(to: directory.appendingPathComponent("settings.json"))
        let store = ConfigStore(baseDirectory: directory)
        let expected = AppSettings(alertsEnabled: false, cpuAlertThreshold: 70)
        #expect(store.loadSettings() == expected)

        let changed = AppSettings(menuBarDisplayMode: .pinnedSummary, activeStreamSeconds: 7, launchAtLogin: true)
        try store.saveSettings(changed)
        #expect(store.loadSettings() == changed)
    }

    @Test("Saved nodes keep the key that app 0.3.1 needs after a downgrade")
    func nodesForOlderApp() throws {
        let node = NodeConfig(
            name: "n", connection: .direct(baseURL: "http://192.0.2.10", allowInsecureTLS: true),
            customURL: "https://example.com", isPinnedInMenuBar: true, isEnabled: false
        )
        let data = try JSONEncoder().encode(node)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["sshTarget"] as? String == "")
        #expect(try JSONDecoder().decode(NodeConfig.self, from: data) == node)
    }

    @Test("Nodes saved with the removed SSH target still load")
    func nodesWithRemovedSSHTarget() throws {
        let directory = try makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ConfigStore(baseDirectory: directory)
        let node = NodeConfig(name: "n", connection: .tailscale(host: "192.0.2.10", port: 9199))
        try store.saveNodes([node])
        let file = directory.appendingPathComponent("nodes.json")
        var saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        saved[0]["sshTarget"] = "admin@192.0.2.10"
        try JSONSerialization.data(withJSONObject: saved).write(to: file)

        let (nodes, invalidFile) = store.loadNodesKeepingInvalidFile()
        #expect(nodes == [node])
        #expect(invalidFile == nil)
    }
}
