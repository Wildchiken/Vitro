import Foundation

/// SSE (text/event-stream) parser per the WHATWG spec:
/// bytes → UTF-8 → split on CRLF / LF / CR → accumulate fields → dispatch on blank line.
/// Comment lines (e.g. `: keep-alive`) are ignored; `retry` is irrelevant here.
struct ServerSentEvent: Sendable, Equatable {
    /// `event` field, defaults to `message`.
    var event: String
    /// Multiple `data` lines joined with `\n`.
    var data: String
}

struct SSEDecoder: Sendable {
    private var lineBuffer: [UInt8] = []
    private var pendingCR = false
    private var data = ""
    private var hasData = false
    private var eventType = ""
    private var isFirstLine = true

    init() {}

    /// Feed raw bytes, returning any complete events.
    mutating func push<S: Sequence>(_ bytes: S) -> [ServerSentEvent] where S.Element == UInt8 {
        var events: [ServerSentEvent] = []
        for byte in bytes {
            if pendingCR {
                pendingCR = false
                if byte == 0x0A { continue } // CRLF: the CR already ended the line.
            }
            switch byte {
            case 0x0A:
                if let event = endLine() { events.append(event) }
            case 0x0D:
                pendingCR = true
                if let event = endLine() { events.append(event) }
            default:
                lineBuffer.append(byte)
            }
        }
        return events
    }

    /// Feed a single byte; a line ending dispatches at most one event.
    mutating func push(byte: UInt8) -> ServerSentEvent? {
        if pendingCR {
            pendingCR = false
            if byte == 0x0A { return nil }
        }
        switch byte {
        case 0x0A:
            return endLine()
        case 0x0D:
            pendingCR = true
            return endLine()
        default:
            lineBuffer.append(byte)
            return nil
        }
    }

    /// End of stream: an event that was not terminated by a blank line is discarded per spec.
    mutating func finish() -> [ServerSentEvent] {
        lineBuffer.removeAll()
        data = ""
        hasData = false
        eventType = ""
        return []
    }

    private mutating func endLine() -> ServerSentEvent? {
        var line = String(decoding: lineBuffer, as: UTF8.self)
        lineBuffer.removeAll(keepingCapacity: true)
        if isFirstLine {
            isFirstLine = false
            if line.hasPrefix("\u{FEFF}") { line.removeFirst() }
        }
        return process(line)
    }

    private mutating func process(_ line: String) -> ServerSentEvent? {
        if line.isEmpty { return dispatch() }
        if line.hasPrefix(":") { return nil }
        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            value = line[line.index(after: colon)...]
            if value.hasPrefix(" ") { value = value.dropFirst() }
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "data":
            data = hasData ? data + "\n" + value : String(value)
            hasData = true
        case "event":
            eventType = String(value)
        default:
            break
        }
        return nil
    }

    private mutating func dispatch() -> ServerSentEvent? {
        defer {
            data = ""
            hasData = false
            eventType = ""
        }
        guard hasData else { return nil }
        return ServerSentEvent(event: eventType.isEmpty ? "message" : eventType, data: data)
    }
}
