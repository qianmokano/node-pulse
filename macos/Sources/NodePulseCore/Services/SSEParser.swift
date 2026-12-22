import Foundation

public struct SSEEvent: Sendable, Equatable {
    public let event: String
    public let data: String

    public init(event: String, data: String) {
        self.event = event
        self.data = data
    }
}

/// Incremental line-based Server-Sent Events parser.
public struct SSEParser: Sendable {
    private var currentEvent: String = "message"
    private var dataLines: [String] = []

    public init() {}

    /// Feeds a single line (without trailing newline). Returns an `SSEEvent` when a blank line terminates an event block.
    public mutating func feed(line rawLine: String) -> SSEEvent? {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine

        if line.isEmpty {
            guard !dataLines.isEmpty else {
                currentEvent = "message"
                return nil
            }
            let evt = SSEEvent(event: currentEvent, data: dataLines.joined(separator: "\n"))
            currentEvent = "message"
            dataLines.removeAll(keepingCapacity: true)
            return evt
        }

        // Comment / keepalive line
        if line.hasPrefix(":") {
            return nil
        }

        if line.hasPrefix("event:") {
            let value = line.dropFirst("event:".count)
            currentEvent = value.trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            var value = line.dropFirst("data:".count)
            if value.first == " " {
                value = value.dropFirst()
            }
            dataLines.append(String(value))
        }
        return nil
    }
}
