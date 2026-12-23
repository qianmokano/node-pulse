import Foundation
import NodePulseCore
import Testing

@Suite("Node Runtime State")
struct NodeRuntimeStateTests {
    private func fixture<T: Decodable>(_ name: String, as type: T.Type, replacing: [String: Any] = [:]) throws -> T {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("protocol/fixtures/\(name)")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for (key, value) in replacing {
            #expect(json[key] != nil)
            json[key] = value
        }
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
    }

    @Test("A polled summary wins over the snapshot left from when the panel was open")
    func prefersPolledSummary() throws {
        var state = NodeRuntimeState()
        state.snapshot = try fixture("snapshot-macos.json", as: TelemetrySnapshot.self)
        #expect(state.effectiveSummary == state.snapshot?.toSummary())

        state.summary = try fixture("summary.json", as: SummaryResponse.self, replacing: ["cpuPercent": 97.5])
        #expect(state.effectiveSummary?.cpuPercent == 97.5)
    }

    @Test("Load is relative to the core count, and unknown without one")
    func loadPercent() throws {
        var state = NodeRuntimeState()
        state.summary = try fixture("summary.json", as: SummaryResponse.self, replacing: ["load1": 5.0])
        #expect(state.loadPercent == nil)

        let snapshot = try fixture("snapshot-macos.json", as: TelemetrySnapshot.self)
        state.snapshot = snapshot
        #expect(state.loadPercent == 5.0 / Double(snapshot.host.cpuCoresLogical) * 100)
    }

    @Test("Formats the age of old values")
    func age() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        #expect(MetricFormatting.age(since: now.addingTimeInterval(5), now: now) == "刚刚")
        #expect(MetricFormatting.age(since: now.addingTimeInterval(-59), now: now) == "刚刚")
        #expect(MetricFormatting.age(since: now.addingTimeInterval(-185), now: now) == "3 分钟前")
        #expect(MetricFormatting.age(since: now.addingTimeInterval(-7_300), now: now) == "2 小时前")
        #expect(MetricFormatting.age(since: now.addingTimeInterval(-200_000), now: now) == "2 天前")
    }
}
