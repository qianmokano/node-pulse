import Foundation
import NodePulseCore
import Testing

@Suite("Telemetry Protocol Decoding")
struct TelemetryDecodingTests {
    private func fixturesDir() -> URL {
        // Resolve relative to this source file: macos/Tests/NodePulseTests/... -> protocol/fixtures
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("protocol/fixtures")
    }

    @Test("Decodes macOS Apple Silicon golden fixture and matches summary fixture")
    func decodesMacOSFixture() throws {
        let dir = fixturesDir()
        let snapData = try Data(contentsOf: dir.appendingPathComponent("snapshot-macos.json"))
        let snap = try JSONDecoder().decode(TelemetrySnapshot.self, from: snapData)

        #expect(snap.schemaVersion == 1)
        #expect(snap.host.hostname == "mac-mini")
        #expect(snap.gpu.available == true)
        #expect(snap.gpu.vendor == "apple")
        #expect(snap.thermal.systemPowerWatts == 14.2)
        #expect(snap.thermal.socPowerWatts == 9.4)
        #expect(snap.docker.runningCount == 2)
        #expect(snap.topProcesses.count == 2)

        let summaryData = try Data(contentsOf: dir.appendingPathComponent("summary.json"))
        let expectedSummary = try JSONDecoder().decode(SummaryResponse.self, from: summaryData)
        #expect(snap.toSummary() == expectedSummary)
    }

    @Test("Decodes Linux NVIDIA golden fixture")
    func decodesLinuxNvidiaFixture() throws {
        let dir = fixturesDir()
        let snapData = try Data(contentsOf: dir.appendingPathComponent("snapshot-linux-nvidia.json"))
        let snap = try JSONDecoder().decode(TelemetrySnapshot.self, from: snapData)

        #expect(snap.host.os == "linux")
        #expect(snap.gpu.vendor == "nvidia")
        #expect(snap.gpu.devices.first?.name == "NVIDIA RTX 4090")
        #expect(snap.gpu.devices.first?.powerWatts == 245.5)
        #expect(snap.docker.containers.first?.health == "healthy")
    }

    @Test("Paused and restarting containers do not count as stopped")
    func containerStates() throws {
        let containers = ["running", "paused", "restarting", "exited", "created"].map {
            #"{"id":"\#($0)","name":"n","image":"i","state":"\#($0)","statusText":""}"#
        }.joined(separator: ",")
        let json = #"{"available":true,"runningCount":1,"stoppedCount":4,"unhealthyCount":0,"containers":[\#(containers)]}"#
        let docker = try JSONDecoder().decode(DockerMetrics.self, from: Data(json.utf8))
        #expect(docker.pausedCount == 1)
        #expect(docker.restartingCount == 1)
        #expect(docker.inactiveCount == 2)
    }

    @Test("Accepts agents that do not report stale values")
    func decodesOlderAgents() throws {
        for name in ["snapshot-macos.json", "summary.json"] {
            let data = try Data(contentsOf: fixturesDir().appendingPathComponent(name))
            var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(json.removeValue(forKey: "disksStale") != nil)
            #expect(json.removeValue(forKey: "dockerStale") != nil)
            let older = try JSONSerialization.data(withJSONObject: json)
            if name == "summary.json" {
                #expect(try JSONDecoder().decode(SummaryResponse.self, from: older).disksStale == nil)
            } else {
                #expect(try JSONDecoder().decode(TelemetrySnapshot.self, from: older).dockerStale == nil)
            }
        }
    }

    @Test("Formats bytes, transfer rates, and uptime cleanly")
    func formattingHelpers() {
        #expect(MetricFormatting.bytes(512) == "512 B")
        #expect(MetricFormatting.bytes(1024 * 1024 * 512) == "512 MB")
        #expect(MetricFormatting.rate(1536) == "1.5K/s")
        #expect(MetricFormatting.uptime(90_000) == "1d 1h")
        #expect(MetricFormatting.uptime(3_660) == "1h 1m")
        #expect(MetricFormatting.uptime(180) == "3m")
    }
}
