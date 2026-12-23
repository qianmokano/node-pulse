import Foundation
import Synchronization

/// Reads one output of a process for as long as it runs. A process blocks once nobody empties its pipe.
final class ProcessOutput: Sendable {
    private struct State {
        var data = Data()
        var isComplete = false
    }

    private let state = Mutex(State())
    let pipe = Pipe()

    /// Keeps only the last `maxBytes`, or everything if nil.
    init(maxBytes: Int? = nil) {
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.state.withLock { state in
                state.data.append(data)
                if let maxBytes { state.data = Data(state.data.suffix(maxBytes)) }
                if data.isEmpty { state.isComplete = true }
            }
        }
    }

    deinit { pipe.fileHandleForReading.readabilityHandler = nil }

    /// Call after the process has exited. The wait is limited because a helper process that it started
    /// can keep the pipe open.
    func finalData() async -> Data {
        for _ in 0..<50 where !state.withLock({ $0.isComplete }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        return state.withLock { $0.data }
    }

    func finalText() async -> String {
        String(decoding: await finalData(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
