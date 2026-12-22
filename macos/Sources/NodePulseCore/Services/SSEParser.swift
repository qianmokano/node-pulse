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
    private var lineBuffer: [UInt8] = []

    public init() {}

    /// Feeds one raw byte. Use this instead of `AsyncBytes.lines`, which drops the blank lines
    /// that terminate SSE events.
    public mutating func feed(byte: UInt8) -> SSEEvent? {
        guard byte == UInt8(ascii: "\n") else {
            lineBuffer.append(byte)
            return nil
        }
        // Drop CR as a byte: Swift treats "\r\n" as a single Character.
        if lineBuffer.last == UInt8(ascii: "\r") {
            lineBuffer.removeLast()
        }
        let line = String(decoding: lineBuffer, as: UTF8.self)
        lineBuffer.removeAll(keepingCapacity: true)
        return feed(line: line)
    }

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
