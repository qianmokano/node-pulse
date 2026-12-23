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
        try Data(#"{"terminalApp":"FutureTerm","cpuAlertThreshold":70,"alertsEnabled":false}"#.utf8)
            .write(to: directory.appendingPathComponent("settings.json"))
        let store = ConfigStore(baseDirectory: directory)
        let expected = AppSettings(alertsEnabled: false, cpuAlertThreshold: 70)
        #expect(store.loadSettings() == expected)

        let changed = AppSettings(terminalApp: .otty, activeStreamSeconds: 7, launchAtLogin: true)
        try store.saveSettings(changed)
        #expect(store.loadSettings() == changed)
    }
}
