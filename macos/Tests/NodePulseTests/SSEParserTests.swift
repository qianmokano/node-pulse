import NodePulseCore
import Testing

@Suite("SSE Parser")
struct SSEParserTests {
    @Test("Parses named events, multiline data, CRLF, and ignores keepalive comments")
    func parsesEventsCorrectly() {
        var parser = SSEParser()

        #expect(parser.feed(line: ": keepalive") == nil)
        #expect(parser.feed(line: "") == nil)

        #expect(parser.feed(line: "event: bootstrap\r") == nil)
        #expect(parser.feed(line: "data: {\"a\":1}\r") == nil)
        let first = parser.feed(line: "\r")
        #expect(first == SSEEvent(event: "bootstrap", data: "{\"a\":1}"))

        #expect(parser.feed(line: "event: snapshot") == nil)
        #expect(parser.feed(line: "data: line1") == nil)
        #expect(parser.feed(line: "data: line2") == nil)
        let second = parser.feed(line: "")
        #expect(second == SSEEvent(event: "snapshot", data: "line1\nline2"))
    }

    @Test("Dispatches events from a raw byte stream", arguments: ["\n", "\r\n"])
    func parsesRawBytes(newline: String) {
        let raw = ["event: bootstrap", "data: {\"name\":\"节点\"}", "", ": keepalive", "", "event: snapshot", "data: 2", "", ""]
            .joined(separator: newline)
        var parser = SSEParser()
        let events = raw.utf8.compactMap { parser.feed(byte: $0) }
        #expect(events == [
            SSEEvent(event: "bootstrap", data: "{\"name\":\"节点\"}"),
            SSEEvent(event: "snapshot", data: "2")
        ])
    }
}
