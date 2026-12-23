import Foundation
import NodePulseCore
import Testing

@Suite("Alert Evaluator")
struct AlertEvaluatorTests {
    @Test("Fires alerts on threshold breach and enforces cooldown")
    func firesAndSuppressesWithinCooldown() {
        var evaluator = AlertEvaluator(cooldownSeconds: 600)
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

    @Test("Fires offline alert when node disconnects")
    func firesOfflineAlert() {
        var evaluator = AlertEvaluator(cooldownSeconds: 300)
        let node = NodeConfig(name: "mac-mini", connection: .tailscale(host: "100.64.0.13", port: 9199))
        let settings = AppSettings(alertsEnabled: true)
        var state = NodeRuntimeState()
        state.status = .offline(OfflineReason(message: "Connection refused"))

        let alerts = evaluator.evaluate(node: node, state: state, settings: settings)
        #expect(alerts.count == 1)
        #expect(alerts.first?.kind == .offline)
    }
}
