import Foundation
import NodePulseCore
import Testing

@Suite("Alert Evaluator")
struct AlertEvaluatorTests {
    @Test("Fires alerts on threshold breach and enforces cooldown")
    func firesAndSuppressesWithinCooldown() {
        var evaluator = AlertEvaluator(cooldownSeconds: 600, sustainedSeconds: 0)
        let node = NodeConfig(name: "vps-sg", connection: .tailscale(host: "100.64.0.2", port: 9199))
        let settings = AppSettings(alertsEnabled: true, cpuAlertThreshold: 90, diskAlertThreshold: 85)

        var state = NodeRuntimeState()
        state.status = .online
        state.summary = SummaryResponse(
            schemaVersion: 1,
            timestamp: "2026-12-22T12:00:00Z",
            hostname: "vps-sg",
            os: "linux",
            arch: "x86_64",
            cpuPercent: 95.2,
            memoryPercent: 50.0,
            gpuPercent: nil,
            maxDiskPercent: 91.0,
            load1: 4.0,
            rxBytesPerSec: 0,
            txBytesPerSec: 0,
            cpuTempC: nil,
            socPowerWatts: nil,
            dockerRunning: 1,
            dockerTotal: 2,
            dockerUnhealthy: 1,
            uptimeSeconds: 1000
        )

        let t0 = Date(timeIntervalSince1970: 1_000_000)
        let first = evaluator.evaluate(node: node, state: state, settings: settings, now: t0)
        #expect(Set(first.map(\.kind)) == [.highCPU, .highDisk, .dockerUnhealthy])

        // Within cooldown: no duplicates
        let second = evaluator.evaluate(node: node, state: state, settings: settings, now: t0.addingTimeInterval(120))
        #expect(second.isEmpty)

        // After cooldown: fires again
        let third = evaluator.evaluate(node: node, state: state, settings: settings, now: t0.addingTimeInterval(601))
        #expect(third.count == 3)
    }

    @Test("Reports a node as offline only after repeated failures")
    func offlineMustLast() {
        var evaluator = AlertEvaluator()
        let node = NodeConfig(name: "mac-mini", connection: .tailscale(host: "100.64.0.13", port: 9199))
        var offline = NodeRuntimeState()
        offline.status = .offline(OfflineReason(message: "Connection refused"))
        var online = NodeRuntimeState()
        online.status = .online
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func kinds(_ state: NodeRuntimeState, at seconds: TimeInterval) -> [AlertKind] {
            evaluator.evaluate(node: node, state: state, settings: AppSettings(), now: t0.addingTimeInterval(seconds))
                .map(\.kind)
        }

        #expect(kinds(offline, at: 0).isEmpty)
        #expect(kinds(offline, at: 10).isEmpty)
        #expect(kinds(online, at: 12).isEmpty)
        #expect(kinds(offline, at: 20).isEmpty)
        #expect(kinds(offline, at: 34).isEmpty)
        #expect(kinds(offline, at: 35) == [.offline])
    }

    @Test("A failure from before sleep does not count after waking")
    func timingRestartsAfterWake() {
        var evaluator = AlertEvaluator()
        let node = NodeConfig(name: "mac-mini", connection: .tailscale(host: "100.64.0.13", port: 9199))
        var state = NodeRuntimeState()
        state.status = .offline(OfflineReason(message: "The network connection was lost"))
        let t0 = Date(timeIntervalSince1970: 1_000_000)

        #expect(evaluator.evaluate(node: node, state: state, settings: AppSettings(), now: t0).isEmpty)
        evaluator.restartTiming()
        let woke = t0.addingTimeInterval(3_600)
        #expect(evaluator.evaluate(node: node, state: state, settings: AppSettings(), now: woke).isEmpty)
    }

    @Test("Ignores a short CPU spike")
    func cpuMustLast() throws {
        var evaluator = AlertEvaluator()
        let node = NodeConfig(name: "vps", connection: .tailscale(host: "100.64.0.2", port: 9199))
        // The CPU of the fixture is above this threshold.
        let busy = AppSettings(cpuAlertThreshold: 1, diskAlertThreshold: 100)
        let calm = AppSettings(cpuAlertThreshold: 100, diskAlertThreshold: 100)
        var state = NodeRuntimeState()
        state.status = .online
        state.summary = try JSONDecoder().decode(SummaryResponse.self, from: Data(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("protocol/fixtures/summary.json")))
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func firesCPU(_ settings: AppSettings, at seconds: TimeInterval) -> Bool {
            evaluator.evaluate(node: node, state: state, settings: settings, now: t0.addingTimeInterval(seconds))
                .contains { $0.kind == .highCPU }
        }

        #expect(!firesCPU(busy, at: 0))
        #expect(!firesCPU(calm, at: 14))
        #expect(!firesCPU(busy, at: 16))
        #expect(firesCPU(busy, at: 31))
    }
}
