import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@MainActor
func testAPIConfigAndSettings() throws {
    let httpsConfig = APIConfig(baseURL: "https://api.deepseek.com/v1/", apiKey: "sk-test")
    try checkEqual(httpsConfig.origin, "https://api.deepseek.com")
    try check(!httpsConfig.isInsecureHTTP, "HTTPS origin must not be flagged insecure")

    let httpRemote = APIConfig(baseURL: "http://proxy.example.com:8080/api/", apiKey: "sk-test")
    try check(httpRemote.isInsecureHTTP, "Non-local HTTP origin must be flagged insecure")

    let httpLocalhost = APIConfig(baseURL: "http://localhost:8000", apiKey: "sk-test")
    let httpLoopback = APIConfig(baseURL: "http://127.0.0.1:8000", apiKey: "sk-test")
    try check(!httpLocalhost.isInsecureHTTP, "localhost HTTP should be allowed without warning")
    try check(!httpLoopback.isInsecureHTTP, "127.0.0.1 HTTP should be allowed without warning")

    let suiteName = "io.github.wildchiken.vitro.tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        throw TestFailure(description: "Could not create isolated UserDefaults suite")
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let keychain = InMemoryKeychainStore()
    let settings = AppSettings(defaults: defaults, keychain: keychain)
    try check(!settings.hasAPIKey, "Fresh settings should not have API key")
    settings.apiKey = "sk-inmemory-123"
    try check(settings.hasAPIKey, "hasAPIKey should reflect stored Keychain value")
    try checkEqual(settings.lastKeychainStatus, errSecSuccess)
    try checkEqual(settings.apiKey, "sk-inmemory-123")
    settings.apiBaseURL = "http://remote.invalid/v1"
    try check(settings.apiConfig.isInsecureHTTP, "Settings apiConfig should propagate insecure HTTP state")
    settings.apiKey = ""
    try check(!settings.hasAPIKey, "Clearing API key should delete from Keychain")

    // Fetched model list survives a relaunch and stays per profile.
    settings.availableModels = ["model-a", "model-b"]
    try check(settings.availableModelsUpdatedAt != nil, "Refresh time should be recorded")
    let second = settings.addProfile(name: "Gateway", baseURL: "https://gw.invalid/v1")
    try checkEqual(settings.activeProfileId, second.id)
    try checkEqual(settings.availableModels, [String]())
    settings.availableModels = ["gw-model"]
    settings.selectProfile(AppSettings.defaultProfileId)
    try checkEqual(settings.availableModels, ["model-a", "model-b"])
    let relaunched = AppSettings(defaults: defaults, keychain: keychain)
    try checkEqual(relaunched.availableModels, ["model-a", "model-b"])
    relaunched.selectProfile(second.id)
    try checkEqual(relaunched.availableModels, ["gw-model"])

    // Starter prompts are opt-in; model info on long images is on by default. Both persist.
    try check(!relaunched.showQuickPrompts, "Quick prompts should be hidden by default")
    try check(relaunched.longImageShowsModelInfo, "Long images should name the model by default")
    relaunched.showQuickPrompts = true
    relaunched.longImageShowsModelInfo = false
    let toggled = AppSettings(defaults: defaults, keychain: keychain)
    try check(toggled.showQuickPrompts && !toggled.longImageShowsModelInfo, "Display toggles should persist")

    // Quick prompts: built-in set until customised; nil restores it.
    try checkEqual(relaunched.quickPrompts.count, 4)
    relaunched.customQuickPrompts = ["Only one"]
    try checkEqual(AppSettings(defaults: defaults, keychain: keychain).quickPrompts, ["Only one"])
    relaunched.customQuickPrompts = nil
    try checkEqual(AppSettings(defaults: defaults, keychain: keychain).quickPrompts.count, 4)
}

func testSSEDecoder() throws {
    let raw = [
        ": keepalive comment",
        "event: message_start",
        "data: {\"type\":\"message_start\",\"message\":{\"id\":\"m1\"}}",
        "",
        "event: content_block_delta\r",
        "data: {\"index\":0,\r",
        "data: \"text\":\"你好，世界！DeepSeek SSE 分片测试\"}\r",
        "\r",
        "event: message_stop",
        "data: {\"type\":\"message_stop\"}",
        "",
        ""
    ].joined(separator: "\n")

    let bytes = Array(raw.utf8)

    var byteDecoder = SSEDecoder()
    var byByte: [ServerSentEvent] = []
    for byte in bytes {
        if let event = byteDecoder.push(byte: byte) {
            byByte.append(event)
        }
    }
    byByte.append(contentsOf: byteDecoder.finish())

    // Split right across multi-byte UTF-8 Chinese scalar boundaries and CRLF boundaries.
    for chunkSize in [1, 2, 3, 5, 11, 29] {
        var chunkDecoder = SSEDecoder()
        var byChunk: [ServerSentEvent] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + chunkSize, bytes.count)
            byChunk.append(contentsOf: chunkDecoder.push(bytes[offset..<end]))
            offset = end
        }
        byChunk.append(contentsOf: chunkDecoder.finish())

        try checkEqual(byChunk.count, byByte.count, "Event count mismatch for chunkSize=\(chunkSize)")
        for (lhs, rhs) in zip(byChunk, byByte) {
            try checkEqual(lhs.event, rhs.event, "Event name mismatch for chunkSize=\(chunkSize)")
            try checkEqual(lhs.data, rhs.data, "Event data mismatch for chunkSize=\(chunkSize)")
        }
    }
    try checkEqual(byByte.count, 3)
    try checkEqual(byByte[1].event, "content_block_delta")
    try check(byByte[1].data.contains("你好，世界！"), "Multi-byte UTF-8 sequence must stay intact across chunks")
}

func testBranches() throws {
    var session = Session(
        id: "s1",
        title: "Branch Test",
        createdAt: Date(timeIntervalSince1970: 100),
        updatedAt: Date(timeIntervalSince1970: 100),
        messages: [],
        rootMessageId: nil
    )

    let u1 = makeUser(id: "u1", content: "Q1")
    let a1 = makeAssistant(id: "a1", text: "A1")
    session = Branches.appendBranch(session, parentId: nil, messages: [.user(u1), .assistant(a1)])
    try checkEqual(Branches.visibleMessages(session).map(\.id), ["u1", "a1"])

    let a2 = makeAssistant(id: "a2", text: "A1 v2")
    session = Branches.appendBranch(session, parentId: "u1", messages: [.assistant(a2)])
    try checkEqual(Branches.visibleMessages(session).map(\.id), ["u1", "a2"])

    let versions = Branches.versions(session)
    try checkEqual(versions["a2"]?.count, 2)
    try checkEqual(versions["a2"]?.ids, ["a1", "a2"])

    session = Branches.selectVersion(session, messageId: "a1")
    try checkEqual(Branches.visibleMessages(session).map(\.id), ["u1", "a1"])

    let u1b = makeUser(id: "u1b", content: "Q1 edited")
    let a1b = makeAssistant(id: "a1b", text: "A1b")
    session = Branches.appendBranch(session, parentId: nil, messages: [.user(u1b), .assistant(a1b)])
    try checkEqual(Branches.visibleMessages(session).map(\.id), ["u1b", "a1b"])
    try checkEqual(Branches.versions(session)["u1b"]?.count, 2)

    session = Branches.selectVersion(session, messageId: "u1")
    try checkEqual(Branches.visibleMessages(session).map(\.id), ["u1", "a1"])
}

func testReplyLogicAndLayout() throws {
    var reply = makeAssistant(id: "r1", status: .pending, stopReason: nil)
    var blockIndexes: [Int: Int] = [:]
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    ReplyLogic.apply(.messageStart(id: "srv-1", usage: nil), to: &reply, now: t0, blockIndexes: &blockIndexes)
    try checkEqual(reply.status, .streaming)

    ReplyLogic.apply(.contentBlockStart(index: 0, block: .thinking("", signature: nil)), to: &reply, now: t0, blockIndexes: &blockIndexes)
    ReplyLogic.apply(.contentBlockDelta(index: 0, delta: .thinking("step 1")), to: &reply, now: t0.addingTimeInterval(1), blockIndexes: &blockIndexes)
    ReplyLogic.apply(.contentBlockStop(index: 0), to: &reply, now: t0.addingTimeInterval(2), blockIndexes: &blockIndexes)

    let toolUse = ServerToolUseBlock(
        id: "srvtoolu_s_1_abc",
        name: "deepseek_web_search",
        input: .search(query: "deepseek ios", queries: ["deepseek ios"]),
        kind: .search
    )
    let searchResult = WebSearchResult(title: "DeepSeek Docs", url: "https://api-docs.deepseek.com", snippet: "API")
    let searchBlock = WebSearchToolResultBlock(
        toolUseId: toolUse.id,
        content: [.result(searchResult)],
        kind: .search
    )
    ReplyLogic.apply(.contentBlockStart(index: 1, block: .serverToolUse(toolUse)), to: &reply, now: t0.addingTimeInterval(2), blockIndexes: &blockIndexes)
    ReplyLogic.apply(.contentBlockStart(index: 2, block: .webSearchToolResult(searchBlock)), to: &reply, now: t0.addingTimeInterval(3), blockIndexes: &blockIndexes)

    let citation = TextCitation(url: "https://api-docs.deepseek.com", title: "DeepSeek Docs")
    ReplyLogic.apply(.contentBlockStart(index: 3, block: .text("", citations: nil)), to: &reply, now: t0.addingTimeInterval(3), blockIndexes: &blockIndexes)
    ReplyLogic.apply(.contentBlockDelta(index: 3, delta: .text("See docs[citation:1].")), to: &reply, now: t0.addingTimeInterval(3.5), blockIndexes: &blockIndexes)
    ReplyLogic.apply(.contentBlockDelta(index: 3, delta: .citation(citation)), to: &reply, now: t0.addingTimeInterval(3.6), blockIndexes: &blockIndexes)
    ReplyLogic.apply(.messageDelta(stopReason: .maxTokens, title: nil, usage: nil), to: &reply, now: t0.addingTimeInterval(4), blockIndexes: &blockIndexes)
    reply = ReplyLogic.settle(reply, status: .done, now: t0.addingTimeInterval(4))

    try check(!ReplyLogic.canContinue(reply), "Replies with server tool blocks cannot continue as prefixes")
    try check(ReplyLogic.isUsableReply(.assistant(reply)) != nil, "Completed reply with text must be usable")

    // Pure thinking + text reply hitting max_tokens CAN continue:
    var continuable = makeAssistant(id: "r2", status: .pending, stopReason: nil)
    var cIdx: [Int: Int] = [:]
    ReplyLogic.apply(.messageStart(id: "srv-2", usage: nil), to: &continuable, now: t0, blockIndexes: &cIdx)
    ReplyLogic.apply(.contentBlockStart(index: 0, block: .text("", citations: nil)), to: &continuable, now: t0, blockIndexes: &cIdx)
    ReplyLogic.apply(.contentBlockDelta(index: 0, delta: .text("Partial answer...")), to: &continuable, now: t0.addingTimeInterval(0.5), blockIndexes: &cIdx)
    ReplyLogic.apply(.messageDelta(stopReason: .maxTokens, title: nil, usage: nil), to: &continuable, now: t0.addingTimeInterval(1), blockIndexes: &cIdx)
    continuable = ReplyLogic.settle(continuable, status: .done, now: t0.addingTimeInterval(1))
    try check(ReplyLogic.canContinue(continuable), "max_tokens reply without tool blocks should be continuable")

    let layout = ReplyLayoutBuilder.build(reply, streaming: false)
    try checkEqual(layout.answer?.text, "See docs[citation:1].")
    try check(!layout.steps.isEmpty, "Thinking/search steps must populate layout.steps")
    try checkEqual(layout.sources.count, 1)
    try checkEqual(layout.searchResults.count, 1)

    // Failed replies always say something readable, also when the server said nothing or sent a web page.
    func notice(_ kind: APIErrorKind, _ message: String, status: Int? = nil) -> String? {
        var failed = makeAssistant(id: "r3", text: "半截", status: .error, stopReason: nil)
        failed.error = ReplyError(kind: kind, message: message, status: status)
        return ReplyNotice.describe(failed, locale: .zhCN)?.text
    }
    try checkEqual(notice(.interrupted, ""), L10n.t("replyCutOff", locale: .zhCN))
    try checkEqual(notice(.http, "Request entity too large", status: 413), L10n.t("replyTooLarge", locale: .zhCN))
    try checkEqual(notice(.http, "<html><body>404</body></html>", status: 404), L10n.t("replyUnexpectedResponse", locale: .zhCN))
    try checkEqual(notice(.protocolError, "{\"hello\": 1}", status: 200), L10n.t("replyUnexpectedResponse", locale: .zhCN))
    try checkEqual(notice(.http, "Model not found", status: 400), "Model not found")
    let silent = makeAssistant(id: "r4", status: .done, stopReason: .endTurn)
    try checkEqual(ReplyNotice.describe(silent, locale: .zhCN)?.text, L10n.t("replyEmpty", locale: .zhCN))
}

/// What a long image draws for a reply: the answer, not the steps on the way to it.
func testReplyAnswerMarkdown() throws {
    let search = ServerToolUseBlock(
        id: "srvtoolu_s_1_xyz",
        name: "deepseek_web_search",
        input: .search(query: "q", queries: ["q"]),
        kind: .search
    )
    var reply = makeAssistant(id: "export", status: .done, stopReason: .endTurn)
    reply.blocks = [
        .text(TextPart(text: "Let me look that up.")),
        .serverToolUse(search),
        .text(TextPart(text: "  The answer.\n")),
    ]
    try checkEqual(ReplyNotice.answerMarkdown(reply, locale: .enUS), "The answer.")

    reply.stopReason = .refusal
    reply.blocks.append(.text(TextPart(text: "I can't help with that.", isTemplate: true)))
    try checkEqual(
        ReplyNotice.answerMarkdown(reply, locale: .enUS), "I can't help with that.",
        "A refused reply's discarded text must not reach an exported image"
    )

    reply.stopReason = .endTurn
    try checkEqual(ReplyNotice.answerMarkdown(reply, locale: .enUS), "The answer.\n\nI can't help with that.")

    reply.blocks = []
    try checkEqual(ReplyNotice.answerMarkdown(reply, locale: .enUS), "")
}

func testRelativeTimeFollowsInterfaceLanguage() throws {
    let now = Date(timeIntervalSince1970: 1_795_000_000)
    func ago(_ seconds: TimeInterval, _ locale: AppLocale) -> String {
        L10n.timeAgo(now.addingTimeInterval(-seconds), now: now, locale: locale)
    }
    try checkEqual(ago(5, .zhCN), "刚刚")
    try checkEqual(ago(-30, .zhCN), "刚刚")
    try checkEqual(ago(5 * 60, .zhCN), "5分钟前")
    try checkEqual(ago(26 * 3600, .zhCN), "昨天")
    try checkEqual(ago(5, .enUS), "just now")
    try checkEqual(ago(5 * 60, .enUS), "5 minutes ago")
    try checkEqual(ago(26 * 3600, .enUS), "yesterday")
}

func testConversationFind() throws {
    let markdown = """
    Some **Otter** facts with `code` and $a = b$ and $\\frac{1}{2}$.

    ```swift
    let a = 1
    let b = 2
    let pet = "otter"
    print(pet)
    ```

    | Name | Note |
    | --- | --- |
    | river | otter, otter |

    - one
    - two otters
    """
    let messages: [Message] = [
        .user(makeUser(id: "u", content: "Tell me about\n\nthe Ötter")),
        .assistant(makeAssistant(id: "a", text: markdown)),
    ]
    let entries = ConversationFind.index(messages, locale: .enUS)

    let hits = ConversationFind.hits(for: "  otter ", in: entries)
    try checkEqual(hits.map(\.messageId), ["u", "a", "a", "a", "a"], "One hit per matching block, in order")
    try checkEqual(hits.map(\.block), [nil, 0, 1, 2, 3], "Block numbers follow the drawn Markdown blocks")
    try checkEqual(hits[0].snippet, "Tell me about the Ötter", "Case, accents and line breaks don't matter")
    try checkEqual(hits[1].snippet, "Some Otter facts with code and a = b and ….", "Snippets are plain text")
    try checkEqual(hits[2].position, 2.5 / 4, "A code match is placed by its line")
    try check(hits[3].snippet.contains("river otter, otter"), "Table cells are searchable")
    try check(ConversationFind.hits(for: "**", in: entries).isEmpty, "Markdown marks are not searchable")
    try check(ConversationFind.hits(for: "frac", in: entries).isEmpty, "Formula source is not searchable")
    try check(ConversationFind.hits(for: " \n ", in: entries).isEmpty, "A blank query finds nothing")
    try checkEqual(ConversationFind.ranges(of: "otter", in: "Otter, ｏｔｔｅｒ, ötter").count, 3)

    var refused = makeAssistant(id: "r", text: "secret otter", stopReason: .refusal)
    refused.blocks.append(.text(TextPart(text: "I can't help with that.", isTemplate: true)))
    let refusedEntries = ConversationFind.index([.assistant(refused)], locale: .enUS)
    try check(ConversationFind.hits(for: "secret", in: refusedEntries).isEmpty, "Refused text stays hidden")
    try checkEqual(ConversationFind.hits(for: "can't help", in: refusedEntries).map(\.block), [nil])
}

@MainActor
func testStreamRedrawInterval() throws {
    try checkEqual(ChatStore.flushInterval(forReplyBytes: 0), .milliseconds(60))
    try checkEqual(ChatStore.flushInterval(forReplyBytes: 15_000), .milliseconds(60))
    try checkEqual(ChatStore.flushInterval(forReplyBytes: 45_000), .milliseconds(160))
    try checkEqual(ChatStore.flushInterval(forReplyBytes: 10_000_000), .milliseconds(400))
}

@MainActor
func testMarkdownStreamingAndNestingLimits() throws {
    // A reply of quote or list markers must not build a tree deep enough to overflow the stack when drawn.
    for doc in [String(repeating: "> ", count: 5000) + "x",
                (0..<300).map { String(repeating: "  ", count: $0) + "- x" }.joined(separator: "\n")] {
        func depth(_ blocks: [MarkdownBlock]) -> Int {
            blocks.map { block in
                switch block {
                case let .quote(children): 1 + depth(children)
                case let .list(_, _, items): 1 + (items.map { depth($0.blocks) }.max() ?? 0)
                default: 0
                }
            }.max() ?? 0
        }
        try checkEqual(depth(MarkdownBlockParser.parse(doc)), MarkdownBlockParser.maxNesting)
    }

    // What streaming shows, one character at a time, must match what the finished reply parses to.
    for doc in ["1. one\n\n2. two\n\n3. three\n\nAfter.", "- a\n\n- b", "$$ $$\n\n~~~\n$$\n\n# not a heading",
                "\\[\\]\n~~~\\]\n\n# inside the fence", "\u{200B}$$\n\n:\n$$", "Text\n\n```\ncode\n\nmore\n```\n\nEnd"] {
        let engine = IncrementalMarkdownEngine()
        var streamed = ""
        var last: [MarkdownBlock] = []
        for character in doc.unicodeScalars {
            streamed.unicodeScalars.append(character)
            last = engine.parse(streamed, isStreaming: true)
        }
        try checkEqual(last, MarkdownBlockParser.parse(doc))
        try checkEqual(engine.parse(doc, isStreaming: false), MarkdownBlockParser.parse(doc))
    }
}

@MainActor
func testIncrementalMarkdownEngine() throws -> (incrementalMs: Double, fullMs: Double, frozenCount: Int, docBytes: Int) {
    let section = """
    ## Section Overview

    Paragraph with **bold**, *italic*, and `inline_code` plus a formula $x^2 + y^2 = z^2$.

    ```swift
    struct StreamBuffer {
        var count: Int

        mutating func append(_ delta: Int) {
            // Blank line inside fence must NOT split frozen boundary:

            count += delta
        }
    }
    ```

    $$
    \\int_0^\\infty e^{-x^2}\\,dx

    = \\frac{\\sqrt{\\pi}}{2}
    $$

    | Key | Value | Status |
    | :--- | :---: | ---: |
    | latency | 16ms | pass |
    | memory | low | ok |

    > Nested quote block line 1
    > Nested quote block line 2

    - Parent item A
      - Child A1
    - Parent item B

    """

    let fullDoc = Array(repeating: section, count: 35).joined(separator: "\n")
    let docBytes = fullDoc.utf8.count
    try check(docBytes > 16_000, "Benchmark markdown doc should exceed 16 KB (got \(docBytes) bytes)")

    let scalars = Array(fullDoc.unicodeScalars)
    let chunkCount = 80
    let step = max(1, (scalars.count + chunkCount - 1) / chunkCount)

    var prefixes: [String] = []
    var idx = step
    while idx < scalars.count {
        prefixes.append(String(String.UnicodeScalarView(scalars[..<idx])))
        idx += step
    }
    prefixes.append(fullDoc)

    let engine = IncrementalMarkdownEngine()
    var incrementalTotal: Double = 0
    var fullTotal: Double = 0

    for prefix in prefixes {
        let t1 = CFAbsoluteTimeGetCurrent()
        let incBlocks = engine.parse(prefix, isStreaming: true)
        incrementalTotal += (CFAbsoluteTimeGetCurrent() - t1)

        let t2 = CFAbsoluteTimeGetCurrent()
        let fullBlocks = MarkdownBlockParser.parse(prefix)
        fullTotal += (CFAbsoluteTimeGetCurrent() - t2)

        try checkEqual(incBlocks, fullBlocks, "AST mismatch at prefix length \(prefix.count)")
    }

    let finalInc = engine.parse(fullDoc, isStreaming: false)
    let finalFull = MarkdownBlockParser.parse(fullDoc)
    try checkEqual(finalInc, finalFull, "Final settled AST mismatch")
    let frozenCount = engine.frozenBlockCount
    try check(frozenCount > 50, "Expected substantial frozen block count, got \(frozenCount)")

    return (incrementalTotal * 1000, fullTotal * 1000, frozenCount, docBytes)
}

func testMarkdownHighlighter() throws -> (coldMs: Double, warmMs: Double) {
    MarkdownHighlighter.clearCache()

    let samples: [(String, String)] = [
        ("swift", """
        import Foundation
        @MainActor final class Cache {
            func compute(_ n: Int) -> Int { return n * 2 } // comment
        }
        """),
        ("python", """
        def fib(n: int) -> int:
            # iterative
            a, b = 0, 1
            for _ in range(n):
                a, b = b, a + b
            return a
        """),
        ("json", "{\"model\": \"deepseek-flash\", \"stream\": true, \"tokens\": 2048}")
    ]

    let coldStart = CFAbsoluteTimeGetCurrent()
    var coldResults: [AttributedString] = []
    for (lang, code) in samples {
        coldResults.append(MarkdownHighlighter.highlight(code, language: lang, isDark: false))
        coldResults.append(MarkdownHighlighter.highlight(code, language: lang, isDark: true))
    }
    let coldMs = (CFAbsoluteTimeGetCurrent() - coldStart) * 1000

    let warmStart = CFAbsoluteTimeGetCurrent()
    var warmResults: [AttributedString] = []
    for _ in 0..<20 {
        for (lang, code) in samples {
            warmResults.append(MarkdownHighlighter.highlight(code, language: lang, isDark: false))
            warmResults.append(MarkdownHighlighter.highlight(code, language: lang, isDark: true))
        }
    }
    let warmMs = (CFAbsoluteTimeGetCurrent() - warmStart) * 1000

    try checkEqual(Array(warmResults.prefix(coldResults.count)), coldResults, "Warm cache results must equal cold results")
    try check(coldResults[0] != coldResults[1], "Light and dark palettes must produce distinct attributes")

    // Long code is drawn in pieces, cut only at line breaks, so no single view outgrows a GPU texture.
    let long = (0..<500).map { "let value\($0) = \($0)" }.joined(separator: "\n") + "\n"
    let pieces = MarkdownHighlighter.pieces(of: AttributedString(long))
    try check(pieces.count > 5, "500 lines are split")
    try check(pieces.allSatisfy { $0.characters.filter { $0 == "\n" }.count < 80 }, "At most 80 lines per piece")
    try checkEqual(pieces.map { String($0.characters) }.joined(separator: "\n"), long, "Nothing is lost between pieces")
    try checkEqual(MarkdownHighlighter.pieces(of: AttributedString("a\nb")).count, 1)

    // Still pictures wrap long lines with a hanging indent instead of starting the rest at column 0.
    let source = "    func store(_ value: String, forKey cacheKey: String, ttlSeconds: Double = 300) {\nshort"
    let wrapped = String(MarkdownHighlighter.hangingWrap(AttributedString(source), columns: 40).characters)
    let lines = wrapped.split(separator: "\n").map(String.init)
    try check(lines.allSatisfy { $0.count <= 40 }, "No line over the limit: \(wrapped)")
    try check(lines.dropFirst().dropLast().allSatisfy { $0.hasPrefix("        ") }, "Continuations are indented: \(wrapped)")
    try checkEqual(wrapped.filter { !$0.isWhitespace }, source.filter { !$0.isWhitespace }, "Nothing is lost")
    MarkdownHighlighter.clearCache()
    return (coldMs, warmMs)
}
