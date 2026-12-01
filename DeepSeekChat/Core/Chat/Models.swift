import Foundation

// Local chat domain model (port of chat-demo `services/chat/types.ts`).
// Sessions are stored as whole documents (JSON) containing the full message tree.

/// Message attachment. `id` is the local identifier (original bytes are stored under it and shared by
/// every message that references it). `serverId` is the Files API file_id — nil for imported data or
/// files not yet uploaded; it is (re)uploaded before sending.
struct FileAttachment: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var serverId: String?
    var name: String
    var size: Int64
    /// Attachment category; imports keep the archive's is_image rather than sniffing MIME.
    var isImage: Bool
    /// Concrete MIME; empty when unknown. Does not affect the image identity.
    var mimeType: String
}

struct UserMessage: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var content: String
    var files: [FileAttachment]
    var createdAt: Date
    var parentId: String?
    /// Currently selected next message; each branch keeps its own selection when switching versions.
    var selectedChildId: String?
}

/// Thinking block: accumulated from thinking_delta; signature arrives via signature_delta.
/// Historical thinking is dropped by the server and never sent back.
struct ThinkingPart: Codable, Hashable, Sendable {
    var thinking: String
    var signature: String?
    /// content_block_start time; absent for imported history.
    var startedAt: Date?
    /// content_block_stop (or reply end) time.
    var endedAt: Date?
    /// Duration only (imported history without event times).
    var elapsedSeconds: Double?
}

/// Text block: accumulated from text_delta, citations appended via citations_delta.
struct TextPart: Codable, Hashable, Sendable {
    var text: String
    var citations: [TextCitation]?
    /// Server template copy: display-only, never used as context or continuation prefix.
    var isTemplate: Bool?
}

/// Server tool call / result blocks are stored verbatim; only read_link ones are sent back.
enum ReplyBlock: Codable, Hashable, Sendable {
    case thinking(ThinkingPart)
    case text(TextPart)
    case serverToolUse(ServerToolUseBlock)
    case webSearchToolResult(WebSearchToolResultBlock)
    case webFetchToolResult(WebFetchToolResultBlock)

    var isToolBlock: Bool {
        switch self {
        case .serverToolUse, .webSearchToolResult, .webFetchToolResult: true
        default: false
        }
    }

    var isTemplate: Bool {
        if case let .text(part) = self { return part.isTemplate == true }
        return false
    }
}

/// pending: request sent, no events yet; streaming: receiving; done: got message_stop;
/// stopped: stopped by the user or app; error: request or stream failed.
enum ReplyStatus: String, Codable, Hashable, Sendable {
    case pending, streaming, done, stopped, error

    var isActive: Bool { self == .pending || self == .streaming }
}

struct ReplyError: Codable, Hashable, Sendable {
    /// `.upload`: re-uploading attachments failed before sending, the request was never sent.
    var kind: APIErrorKind
    var message: String
    var status: Int?
    var localMessage: LocalMessage?
    /// Upload only: whether retrying may succeed (network, rate limit, busy).
    var retryable: Bool?
}

struct AssistantMessage: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var createdAt: Date
    /// nil when not recorded; continuation then uses the default model.
    var model: String?
    /// Whether deep thinking was enabled for the request.
    var thinking: Bool?
    /// Whether deepseek_web_search was declared (deepseek_read_url is always declared).
    var search: Bool?
    /// Snapshot of the system info for this request; continuation reuses it.
    var latestReminder: String?
    /// Whether this reply may serve as a continuation prefix (still subject to status/content rules).
    var prefix: Bool
    var status: ReplyStatus
    /// Recognised blocks in arrival order; continuation appends after existing ones.
    var blocks: [ReplyBlock]
    var stopReason: StopReason?
    /// Usage of the latest request (updated after continuation).
    var usage: MessageUsage?
    var error: ReplyError?
    var parentId: String?
    var selectedChildId: String?
    var interruptedByBackground: Bool? = nil

    /// Concatenated text of all non-template text blocks (copy / "has answer" checks).
    var replyText: String {
        blocks.reduce(into: "") { result, block in
            if case let .text(part) = block, part.isTemplate != true { result += part.text }
        }
    }

    /// UTF-8 bytes of the text and thinking so far.
    var contentBytes: Int {
        blocks.reduce(0) { total, block in
            switch block {
            case let .text(part): total + part.text.utf8.count
            case let .thinking(part): total + part.thinking.utf8.count
            default: total
            }
        }
    }
}

enum Message: Codable, Hashable, Identifiable, Sendable {
    case user(UserMessage)
    case assistant(AssistantMessage)

    var id: String {
        switch self {
        case let .user(m): m.id
        case let .assistant(m): m.id
        }
    }

    var parentId: String? {
        get {
            switch self {
            case let .user(m): m.parentId
            case let .assistant(m): m.parentId
            }
        }
        set {
            switch self {
            case var .user(m): m.parentId = newValue; self = .user(m)
            case var .assistant(m): m.parentId = newValue; self = .assistant(m)
            }
        }
    }

    var selectedChildId: String? {
        get {
            switch self {
            case let .user(m): m.selectedChildId
            case let .assistant(m): m.selectedChildId
            }
        }
        set {
            switch self {
            case var .user(m): m.selectedChildId = newValue; self = .user(m)
            case var .assistant(m): m.selectedChildId = newValue; self = .assistant(m)
            }
        }
    }

    var createdAt: Date {
        switch self {
        case let .user(m): m.createdAt
        case let .assistant(m): m.createdAt
        }
    }

    var user: UserMessage? {
        if case let .user(m) = self { m } else { nil }
    }

    var assistant: AssistantMessage? {
        if case let .assistant(m) = self { m } else { nil }
    }
}

struct Session: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    /// Every message of every branch, in creation order.
    var messages: [Message]
    /// First message of the selected path; nil for an empty session.
    var rootMessageId: String?
    var pinned: Bool
    /// Optional per-session custom system prompt (`nil` = follow global settings).
    var systemPrompt: String?
    /// Per-conversation model override (`nil` = inherit last assistant model or active profile default).
    var model: String?
    /// Per-conversation DeepThink toggle (`nil` = off).
    var thinking: Bool?
    /// Per-conversation Search toggle (`nil` = off).
    var search: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, updatedAt, messages, rootMessageId, pinned, systemPrompt, model, thinking, search
    }

    init(
        id: String,
        title: String,
        createdAt: Date,
        updatedAt: Date,
        messages: [Message],
        rootMessageId: String?,
        pinned: Bool = false,
        systemPrompt: String? = nil,
        model: String? = nil,
        thinking: Bool? = nil,
        search: Bool? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messages = messages
        self.rootMessageId = rootMessageId
        self.pinned = pinned
        self.systemPrompt = systemPrompt
        self.model = model
        self.thinking = thinking
        self.search = search
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        messages = try c.decode([Message].self, forKey: .messages)
        rootMessageId = try c.decodeIfPresent(String.self, forKey: .rootMessageId)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        thinking = try c.decodeIfPresent(Bool.self, forKey: .thinking)
        search = try c.decodeIfPresent(Bool.self, forKey: .search)
    }

    var summary: SessionSummary {
        SessionSummary(
            id: id,
            title: title,
            createdAt: createdAt,
            updatedAt: updatedAt,
            pinned: pinned,
            lastPreview: computeLastPreview()
        )
    }

    /// How much of a message the list preview reads.
    static let previewSourceLimit = 2_000

    /// Plain-text single-line excerpt of the latest reply (falling back to the latest user message)
    /// for compact Notes-density sidebar rows.
    func computeLastPreview() -> String? {
        let visible = Branches.visibleMessages(self)
        var rawText: String?
        for message in visible.reversed() {
            if case let .assistant(reply) = message {
                let text = reply.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    rawText = text
                    break
                }
            }
        }
        if rawText == nil {
            for message in visible.reversed() {
                if case let .user(user) = message {
                    let text = user.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        rawText = text
                        break
                    }
                }
            }
        }
        guard let rawText else { return nil }
        // The preview is 120 characters, and this runs on every redraw of a streaming reply: parse only the start.
        var cleaned = Self.stripMarkdownForPreview(String(rawText.prefix(Self.previewSourceLimit)))
        if cleaned.count <= 120 && rawText.count > Self.previewSourceLimit {
            cleaned = Self.stripMarkdownForPreview(rawText)
        }
        guard !cleaned.isEmpty else { return nil }
        return Self.truncateOnWordBoundary(cleaned, maxLength: 120)
    }

    static func isASCIIWordCharacter(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        let v = scalar.value
        return (v >= 0x30 && v <= 0x39) // 0-9
            || (v >= 0x41 && v <= 0x5A) // A-Z
            || (v >= 0x61 && v <= 0x7A) // a-z
            || v == 0x5F                // _
    }

    static func truncateOnWordBoundary(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength, maxLength > 1 else { return text }
        let hardEnd = text.index(text.startIndex, offsetBy: maxLength - 1)
        var end = snapEndToWordBoundary(in: text, candidate: hardEnd, lowerLimit: text.startIndex)
        if end == text.startIndex {
            end = hardEnd
        }
        var prefix = String(text[..<end]).trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "·")))
        if prefix.isEmpty {
            prefix = String(text.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces)
        }
        return prefix + "…"
    }

    static func snapEndToWordBoundary(in text: String, candidate: String.Index, lowerLimit: String.Index) -> String.Index {
        guard candidate < text.endIndex, candidate > lowerLimit else { return candidate }
        var idx = candidate
        let minAllowed = text.index(candidate, offsetBy: -24, limitedBy: lowerLimit) ?? lowerLimit
        let floor = max(minAllowed, lowerLimit)
        while idx > floor,
              isASCIIWordCharacter(text[text.index(before: idx)]),
              isASCIIWordCharacter(text[idx]) {
            idx = text.index(before: idx)
        }
        // Only accept if we actually reached a non-word boundary (didn't hit max-backtrack mid-word)
        if idx > lowerLimit && isASCIIWordCharacter(text[text.index(before: idx)]) && isASCIIWordCharacter(text[idx]) {
            return candidate
        }
        return idx
    }

    static func stripMarkdownForPreview(_ raw: String) -> String {
        let blocks = MarkdownBlockParser.parse(raw)
        let isCJK = raw.range(of: #"\p{Han}"#, options: .regularExpression) != nil
        var segments: [String] = []
        collectPreviewSegments(from: blocks, isCJK: isCJK, into: &segments)
        let separator = isCJK ? "·" : " · "
        return segments.joined(separator: separator)
    }

    private static func collectPreviewSegments(from blocks: [MarkdownBlock], isCJK: Bool, into segments: inout [String]) {
        for block in blocks {
            switch block {
            case let .paragraph(raw), let .heading(_, raw):
                let cleaned = cleanInlineSegment(raw, isCJK: isCJK)
                if !cleaned.isEmpty {
                    segments.append(cleaned)
                }
            case let .code(_, code, _):
                let collapsed = code.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !collapsed.isEmpty {
                    segments.append(collapsed)
                }
            case let .math(tex, _):
                let collapsed = tex.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if !collapsed.isEmpty {
                    segments.append(collapsed)
                }
            case let .quote(inner):
                collectPreviewSegments(from: inner, isCJK: isCJK, into: &segments)
            case let .list(_, _, items):
                for item in items {
                    collectPreviewSegments(from: item.blocks, isCJK: isCJK, into: &segments)
                }
            case let .table(table):
                for cell in table.header {
                    let cleaned = cleanInlineSegment(cell, isCJK: isCJK)
                    if !cleaned.isEmpty { segments.append(cleaned) }
                }
                for row in table.rows {
                    for cell in row {
                        let cleaned = cleanInlineSegment(cell, isCJK: isCJK)
                        if !cleaned.isEmpty { segments.append(cleaned) }
                    }
                }
            case .thematicBreak:
                break
            }
        }
    }

    private static func cleanInlineSegment(_ raw: String, isCJK: Bool) -> String {
        let inlines = MarkdownInlineParser.parse(raw)
        let rawPlain = inlines.map { node -> String in
            switch node {
            case .softBreak, .hardBreak: " "
            case .citation: ""
            default: node.plainText
            }
        }.joined()
        var collapsed = rawPlain.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if isCJK {
            let cjkPunct = "\u{3001}-\u{301F}\u{FF01}-\u{FF0F}\u{FF1A}-\u{FF20}\u{FF3B}-\u{FF40}\u{FF5B}-\u{FF60}"
            collapsed = collapsed.replacingOccurrences(
                of: "(?<=[\\p{Han}" + cjkPunct + "]) (?=[\\p{Han}" + cjkPunct + "])",
                with: "",
                options: .regularExpression
            )
            collapsed = collapsed.replacingOccurrences(
                of: "(?<=[" + cjkPunct + "]) ",
                with: "",
                options: .regularExpression
            )
            collapsed = collapsed.replacingOccurrences(
                of: " (?=[" + cjkPunct + "])",
                with: "",
                options: .regularExpression
            )
        }
        return collapsed
    }
}

/// List metadata; messages load only when a session is opened.
struct SessionSummary: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var title: String
    var createdAt: Date
    var updatedAt: Date
    var pinned: Bool
    var lastPreview: String?

    private enum CodingKeys: String, CodingKey {
        case id, title, createdAt, updatedAt, pinned, lastPreview
    }

    init(
        id: String,
        title: String,
        createdAt: Date,
        updatedAt: Date,
        pinned: Bool = false,
        lastPreview: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.pinned = pinned
        self.lastPreview = lastPreview
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        lastPreview = try c.decodeIfPresent(String.self, forKey: .lastPreview)
    }
}

/// Original bytes of an attachment, keyed by `FileAttachment.id`.
struct StoredFile: Sendable {
    var id: String
    var data: Data
}

enum IDGenerator {
    static func make() -> String { UUID().uuidString.lowercased() }
}
