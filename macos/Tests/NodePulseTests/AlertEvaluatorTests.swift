import Foundation
import NodePulseCore
import Testing

@Suite("Alert Evaluator")
struct AlertEvaluatorTests {
    @Test("Alerts once per problem, reminds hours later, and limits recurring problems")
    func firesOncePerProblem() {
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

        func count(at seconds: TimeInterval, _ settings: AppSettings) -> Int {
            evaluator.evaluate(node: node, state: state, settings: settings, now: t0.addingTimeInterval(seconds)).count
        }
        // Still the same problems, so only a reminder follows.
        #expect(count(at: 601, settings) == 0)
        #expect(count(at: 21_599, settings) == 0)
        #expect(count(at: 21_600, settings) == 3)

        // CPU and disk recover and return: held back by the cooldown, then alerted without the reminder wait.
        let calm = AppSettings(alertsEnabled: true, cpuAlertThreshold: 100, diskAlertThreshold: 100)
        #expect(count(at: 21_700, calm) == 0)
        #expect(count(at: 21_800, settings) == 0)
        #expect(count(at: 22_200, settings) == 2)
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

    @Test("Unreadable disks and containers neither end nor start a problem")
    func staleValuesAreSkipped() {
        var evaluator = AlertEvaluator(sustainedSeconds: 0)
        let node = NodeConfig(name: "vps", connection: .tailscale(host: "100.64.0.2", port: 9199))
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        func kinds(disk: Double, unhealthy: Int, isStale: Bool?, at seconds: TimeInterval) -> [AlertKind] {
            var state = NodeRuntimeState()
            state.status = .online
            state.summary = SummaryResponse(
                schemaVersion: 1, timestamp: "", hostname: "vps", os: "linux", arch: "x86_64",
                cpuPercent: 1, memoryPercent: 1, gpuPercent: nil, maxDiskPercent: disk, disksStale: isStale,
                load1: 0, rxBytesPerSec: 0, txBytesPerSec: 0, cpuTempC: nil, socPowerWatts: nil,
                dockerRunning: 1, dockerTotal: 1, dockerUnhealthy: unhealthy, dockerStale: isStale, uptimeSeconds: 1
            )
            return evaluator.evaluate(
                node: node, state: state, settings: AppSettings(), now: t0.addingTimeInterval(seconds)
            ).map(\.kind)
        }

        #expect(kinds(disk: 95, unhealthy: 1, isStale: true, at: 0).isEmpty)
        #expect(kinds(disk: 95, unhealthy: 1, isStale: nil, at: 10) == [.highDisk, .dockerUnhealthy])
        #expect(kinds(disk: 0, unhealthy: 0, isStale: true, at: 20).isEmpty)
        // Still the same problems, so the shorter cooldown for new ones does not apply.
        #expect(kinds(disk: 95, unhealthy: 1, isStale: false, at: 700).isEmpty)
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
