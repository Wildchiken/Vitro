import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Lightweight Test Harness

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) throws {
    if !condition() {
        throw TestFailure(description: "Assertion failed (line \(line)): \(message)")
    }
}

private func checkEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ message: String = "", line: Int = #line) throws {
    if lhs != rhs {
        let label = message.isEmpty ? "" : "\(message) — "
        throw TestFailure(description: "Equality failed (line \(line)): \(label)got \(lhs), expected \(rhs)")
    }
}

private func makeUser(id: String, content: String, files: [FileAttachment] = [], parentId: String? = nil) -> UserMessage {
    UserMessage(id: id, content: content, files: files, createdAt: Date(timeIntervalSince1970: 1_700_000_000), parentId: parentId)
}

private func makeAssistant(
    id: String,
    text: String = "",
    status: ReplyStatus = .done,
    stopReason: StopReason? = .endTurn,
    parentId: String? = nil
) -> AssistantMessage {
    let blocks: [ReplyBlock] = text.isEmpty ? [] : [.text(TextPart(text: text, citations: nil, isTemplate: nil))]
    return AssistantMessage(
        id: id,
        createdAt: Date(timeIntervalSince1970: 1_700_000_001),
        model: ChatModel.default,
        thinking: false,
        search: false,
        prefix: true,
        status: status,
        blocks: blocks,
        stopReason: stopReason,
        parentId: parentId
    )
}

// MARK: - Test Doubles

private final class MockDeepSeekClient: DeepSeekClientProtocol, @unchecked Sendable {
    private let handler: @Sendable (CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error>

    init(handler: @escaping @Sendable (CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error>) {
        self.handler = handler
    }

    func verifyAPIKey(_ config: APIConfig) async throws -> [String] { ["deepseek-flash"] }

    func fetchBalance(_ config: APIConfig) async throws -> AccountBalance {
        AccountBalance(isAvailable: true, balanceInfos: [
            BalanceInfo(currency: "CNY", totalBalance: "28.40", grantedBalance: "0.00", toppedUpBalance: "28.40")
        ])
    }

    func uploadFile(_ config: APIConfig, data: Data, filename: String, mimeType: String, purpose: FilePurpose?) async throws -> FileObject {
        FileObject(id: "srv-\(filename)", sizeBytes: data.count, filename: filename, mimeType: mimeType)
    }

    func deleteFile(_ config: APIConfig, fileId: String) async throws {}

    func streamMessage(_ config: APIConfig, body: CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error> {
        handler(body)
    }

    func transcribe(_ config: APIConfig, audio: Data, filename: String, mimeType: String) async throws -> String { "" }

    func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

@MainActor
private final class MockDrafts: DraftPreparing {
    var queued: [String?: PreparedDraft] = [:]
    var clearedSent: [String?] = []

    func prepareDraft(_ sessionId: String?) -> PreparedDraft? { queued[sessionId] }
    func clearSent(_ sessionId: String?) {
        clearedSent.append(sessionId)
        queued[sessionId] = nil
    }
    func clear(_ sessionId: String?) { queued[sessionId] = nil }
    func clearAll() { queued.removeAll() }
}

@MainActor
private final class MockUploads: FileUploading {
    func serverId(for id: String) -> String? { nil }
    func upload(id: String, data: Data, name: String, isImage: Bool, mimeType: String) async throws -> String { "srv-\(id)" }
    func cancel(_ id: String) {}
    func cancelAll() {}
}

@MainActor
private final class MockReadAloud: ReadAloudControlling {
    var stopCount = 0
    func stop() { stopCount += 1 }
}

@MainActor
private final class MockToast: ToastPresenting {
    var shown: [(String, AppNoticeStyle)] = []
    var lastAction: ToastAction?
    func show(_ text: String, style: AppNoticeStyle, link: URL?, linkTitle: String?, action: ToastAction?) {
        shown.append((text, style))
        lastAction = action
    }
}

private actor ControlledSessionRepository: SessionPersisting {
    let base: SessionRepository
    var saveDelayMs: UInt64 = 0
    var failRename = false
    var failSetPinned = false

    init(root: URL) {
        self.base = SessionRepository(root: root)
    }

    func setBehavior(saveDelayMs: UInt64? = nil, failRename: Bool? = nil, failSetPinned: Bool? = nil) {
        if let saveDelayMs { self.saveDelayMs = saveDelayMs }
        if let failRename { self.failRename = failRename }
        if let failSetPinned { self.failSetPinned = failSetPinned }
    }

    func loadSummaries() async throws -> [SessionSummary] {
        try await base.loadSummaries()
    }

    func loadSession(_ id: String) async throws -> Session? {
        try await base.loadSession(id)
    }

    func save(_ session: Session, files: [StoredFile]) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        try await base.save(session, files: files)
    }

    func rename(_ id: String, title: String) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        if failRename { throw CocoaError(.fileWriteUnknown) }
        try await base.rename(id, title: title)
    }

    func setPinned(_ id: String, pinned: Bool) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        if failSetPinned { throw CocoaError(.fileWriteUnknown) }
        try await base.setPinned(id, pinned: pinned)
    }

    func delete(_ id: String) async throws {
        if saveDelayMs > 0 { try? await Task.sleep(for: .milliseconds(saveDelayMs)) }
        try await base.delete(id)
    }

    func loadFile(_ id: String) async -> Data? {
        await base.loadFile(id)
    }

    nonisolated func loadFileSync(_ id: String) -> Data? {
        base.loadFileSync(id)
    }

    func loadAllSessions() async throws -> [Session] {
        try await base.loadAllSessions()
    }

    func replaceAll(sessions: [Session], files: [StoredFile]) async throws -> [SessionSummary] {
        try await base.replaceAll(sessions: sessions, files: files)
    }

    func searchSessions(query: String) async throws -> [SessionSearchHit] {
        try await base.searchSessions(query: query)
    }
}

// MARK: - Suites

@MainActor
private func testAPIConfigAndSettings() throws {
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
}

private func testSSEDecoder() throws {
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

private func testBranches() throws {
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

private func testReplyLogicAndLayout() throws {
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
}

@MainActor
private func testIncrementalMarkdownEngine() throws -> (incrementalMs: Double, fullMs: Double, frozenCount: Int, docBytes: Int) {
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

private func testMarkdownHighlighter() throws -> (coldMs: Double, warmMs: Double) {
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
    MarkdownHighlighter.clearCache()
    return (coldMs, warmMs)
}

private func testSessionRepository() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-repo-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let initial = try await repo.loadSummaries()
    try check(initial.isEmpty, "Empty directory should yield no summaries")

    let fileData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x01, 0x02])
    let file = FileAttachment(id: "f1", serverId: nil, name: "img.png", size: Int64(fileData.count), isImage: true, mimeType: "image/png")
    let u1 = makeUser(id: "u1", content: "Hello repo", files: [file])
    let a1 = makeAssistant(id: "a1", text: "Hi there", parentId: "u1")
    var session = Session(id: "sess-1", title: "Original", createdAt: Date(), updatedAt: Date(), messages: [.user(u1), .assistant(a1)], rootMessageId: "u1")

    try await repo.save(session, files: [StoredFile(id: "f1", data: fileData)])
    let summaries1 = try await repo.loadSummaries()
    try checkEqual(summaries1.map(\.id), ["sess-1"])

    let loadedFile = await repo.loadFile("f1")
    try checkEqual(loadedFile, fileData)

    try await repo.rename("sess-1", title: "Renamed")
    let loaded = try await repo.loadSession("sess-1")
    try checkEqual(loaded?.title, "Renamed")

    session.id = "sess-2"
    session.title = "Replaced"
    let replacedSummaries = try await repo.replaceAll(sessions: [session], files: [StoredFile(id: "f2", data: fileData)])
    try checkEqual(replacedSummaries.map(\.id), ["sess-2"])
    let staleSession = try await repo.loadSession("sess-1")
    try check(staleSession == nil, "replaceAll must remove stale sessions")
    let loadedF2 = await repo.loadFile("f2")
    try checkEqual(loadedF2, fileData)

    try await repo.delete("sess-2")
    let remaining = try await repo.loadSummaries()
    try check(remaining.isEmpty, "delete should empty summaries")
}

@MainActor
private func testChatStoreStreamingAndCancellation() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-store-test-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let suiteName = "io.github.wildchiken.vitro.storetests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        throw TestFailure(description: "Could not allocate defaults suite")
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore())
    settings.apiKey = "sk-mock"
    let repo = SessionRepository(root: tempDir)
    let drafts = MockDrafts()
    let uploads = MockUploads()
    let readAloud = MockReadAloud()
    let toast = MockToast()

    // 1. Streaming hot/cold isolation + completion + derivedView + export
    let client = MockDeepSeekClient { _ in
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "msg-1", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .text("", citations: nil)))
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("Partial chunk ")))
                try? await Task.sleep(for: .milliseconds(160))
                if Task.isCancelled { continuation.finish(); return }
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("Final chunk.")))
                continuation.yield(.contentBlockStop(index: 0))
                continuation.yield(.messageDelta(stopReason: .endTurn, title: "Auto Title", usage: nil))
                continuation.yield(.messageStop)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: uploads,
        readAloud: readAloud,
        toast: toast
    )
    await store.initialize()
    try check(store.ready, "ChatStore should become ready")

    drafts.queued[nil] = PreparedDraft(text: "Explain Swift concurrency", files: [])
    try check(store.send(from: nil), "send(from: nil) must succeed with queued draft")
    guard let sid = store.lastActiveSessionId else { throw TestFailure(description: "Missing lastActiveSessionId after send") }

    try await Task.sleep(for: .milliseconds(90))
    guard let active = store.activeStream(for: sid) else {
        throw TestFailure(description: "Expected activeStream while generation is in-flight")
    }
    try check(active.revision > 0, "Expected Hot-path activeStream revision to advance after 60ms flush")
    try check(active.reply.replyText.contains("Partial chunk"), "Hot stream should reflect partial text")

    let coldReplyDuringStream = store.session(sid)?.messages.last?.assistant
    try checkEqual(coldReplyDuringStream?.replyText ?? "", "", "Cold sessionCache must stay untouched during 60ms streaming deltas")

    while store.isStreaming(sid) {
        try await Task.sleep(for: .milliseconds(20))
    }

    try check(store.activeStream(for: sid) == nil, "activeStream must be cleared after completion")
    let finishedSession = store.session(sid)
    try checkEqual(finishedSession?.title, "Auto Title")
    try checkEqual(finishedSession?.messages.last?.assistant?.replyText, "Partial chunk Final chunk.")
    try checkEqual(finishedSession?.messages.last?.assistant?.status, .done)

    let derived = store.derivedView(for: sid)
    try checkEqual(derived?.path.count, 2)
    let md = store.exportMarkdown(for: sid) ?? ""
    try check(md.contains("# Auto Title") && md.contains("Partial chunk Final chunk."), "Exported markdown mismatch")

    // 2. Cancellation
    let slowClient = MockDeepSeekClient { _ in
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "msg-2", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .text("", citations: nil)))
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("Generating...")))
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(50))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    let cancelStore = ChatStore(
        client: slowClient,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: uploads,
        readAloud: readAloud,
        toast: toast
    )
    await cancelStore.initialize()
    drafts.queued[nil] = PreparedDraft(text: "Slow prompt", files: [])
    try check(cancelStore.send(from: nil), "send should start slow stream")
    guard let cancelSid = cancelStore.lastActiveSessionId else { throw TestFailure(description: "Missing cancel session id") }
    try await Task.sleep(for: .milliseconds(80))
    cancelStore.stop(cancelSid)
    while cancelStore.isStreaming(cancelSid) {
        try await Task.sleep(for: .milliseconds(20))
    }
    try checkEqual(cancelStore.session(cancelSid)?.messages.last?.assistant?.status, .stopped)
}

private func testHistoryArchiveRoundTrip() throws {
    let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
    let img = FileAttachment(id: "img-1", serverId: nil, name: "chart.png", size: Int64(pngBytes.count), isImage: true, mimeType: "image/png")
    let u = makeUser(id: "u1", content: "Analyze chart", files: [img])
    let a = makeAssistant(id: "a1", text: "Looks upward.", parentId: "u1")
    let session = Session(
        id: "arch-1",
        title: "Archive Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_001),
        messages: [.user(u), .assistant(a)],
        rootMessageId: "u1"
    )

    let zipURL = try HistoryArchive.exportArchive(sessions: [session], loadFile: { id in
        id == "img-1" ? pngBytes : nil
    }, locale: .enUS)
    defer { try? FileManager.default.removeItem(at: zipURL.deletingLastPathComponent()) }

    let (importedSessions, importedFiles) = try HistoryArchive.importArchive(from: zipURL)
    try checkEqual(importedSessions.count, 1)
    try checkEqual(importedSessions[0].id, "arch-1")
    try checkEqual(importedSessions[0].title, "Archive Session")
    try checkEqual(importedSessions[0].messages.count, 2)
    try checkEqual(importedFiles.count, 1)
    try checkEqual(importedFiles[0].data, pngBytes)
}

@MainActor
private func testChatStoreSoftDeleteAndUndo() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-soft-delete-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let fileBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let attachment = FileAttachment(id: "file-soft-1", serverId: nil, name: "note.png", size: Int64(fileBytes.count), isImage: true, mimeType: "image/png")
    let u1 = makeUser(id: "sd-u1", content: "Soft delete test", files: [attachment])
    let a1 = makeAssistant(id: "sd-a1", text: "Preserved reply", parentId: u1.id)
    let sid = "session-soft-delete"
    let session = Session(
        id: sid,
        title: "Soft Delete Target",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(u1), .assistant(a1)],
        rootMessageId: u1.id
    )
    try await repo.save(session, files: [StoredFile(id: attachment.id, data: fileBytes)])

    let suite = "ds-soft-delete-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let drafts = MockDrafts()
    let uploads = MockUploads()
    let readAloud = MockReadAloud()
    let toast = MockToast()
    let client = MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: uploads,
        readAloud: readAloud,
        toast: toast
    )
    await store.initialize()
    try checkEqual(store.sessions.map(\.id), [sid], "Session should be loaded before softDelete")
    store.select(sid)
    try await Task.sleep(for: .milliseconds(30))
    try checkEqual(store.lastActiveSessionId, sid)

    // 1. Soft delete hides session immediately & exposes Undo action without touching disk yet.
    store.softDelete(sid, commitDelay: .milliseconds(140))
    try check(store.sessions.isEmpty, "softDelete must remove session immediately from visible list")
    try check(store.lastActiveSessionId == nil, "softDelete of active session must clear lastActiveSessionId")
    try check(toast.lastAction != nil, "softDelete must present an Undo toast action")
    let preservedOnDiskBeforeCommit = try await repo.loadSession(sid)
    try check(preservedOnDiskBeforeCommit != nil, "Repository must retain session during undo window")

    // 2. Undo restores session, lastActiveSessionId, and keeps attachments intact past original timer.
    toast.lastAction?.handler()
    try checkEqual(store.sessions.map(\.id), [sid], "undoDelete must restore session summary")
    try checkEqual(store.lastActiveSessionId, sid, "undoDelete must restore lastActiveSessionId")
    try await Task.sleep(for: .milliseconds(180))
    let preservedAfterUndo = try await repo.loadSession(sid)
    let preservedFileAfterUndo = await repo.loadFile(attachment.id)
    try check(preservedAfterUndo != nil && preservedFileAfterUndo == fileBytes, "undoDelete must cancel disk deletion")

    // 3. Soft delete without undo commits permanent disk removal after commitDelay.
    store.softDelete(sid, commitDelay: .milliseconds(60))
    try await Task.sleep(for: .milliseconds(180))
    let deletedSession = try await repo.loadSession(sid)
    let deletedFile = await repo.loadFile(attachment.id)
    try check(deletedSession == nil && deletedFile == nil, "Repository must delete session and orphaned files after commitDelay")
}

@MainActor
private func testPinnedSessionMigrationAndGrouping() async throws {
    // 1. Legacy JSON without "pinned" key must decode as pinned == false for both Session and SessionSummary.
    let legacyUser = makeUser(id: "pin-u1", content: "Legacy hello")
    let sampleSession = Session(
        id: "legacy-session-1",
        title: "Legacy Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_050),
        messages: [.user(legacyUser)],
        rootMessageId: legacyUser.id,
        pinned: true
    )
    let encoder = JSONEncoder()
    let rawSessionObj = try JSONSerialization.jsonObject(with: encoder.encode(sampleSession)) as? [String: Any]
    var strippedSessionObj = rawSessionObj ?? [:]
    strippedSessionObj.removeValue(forKey: "pinned")
    let legacySessionData = try JSONSerialization.data(withJSONObject: strippedSessionObj)
    let decodedSession = try JSONDecoder().decode(Session.self, from: legacySessionData)
    try checkEqual(decodedSession.pinned, false, "Legacy Session JSON without pinned key must decode as false")

    let rawSummaryObj = try JSONSerialization.jsonObject(with: encoder.encode(sampleSession.summary)) as? [String: Any]
    var strippedSummaryObj = rawSummaryObj ?? [:]
    strippedSummaryObj.removeValue(forKey: "pinned")
    let legacySummaryData = try JSONSerialization.data(withJSONObject: strippedSummaryObj)
    let decodedSummary = try JSONDecoder().decode(SessionSummary.self, from: legacySummaryData)
    try checkEqual(decodedSummary.pinned, false, "Legacy SessionSummary JSON without pinned key must decode as false")

    // 2. SessionRepository.setPinned persists on disk and sorts pinned sessions ahead of newer unpinned ones.
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-pinned-sessions-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let oldId = "session-old-pinned"
    let newId = "session-newer-unpinned"
    let oldSession = Session(
        id: oldId,
        title: "Older Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(makeUser(id: "old-u1", content: "Older"))],
        rootMessageId: "old-u1"
    )
    let newSession = Session(
        id: newId,
        title: "Newer Session",
        createdAt: Date(timeIntervalSince1970: 1_700_000_200),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
        messages: [.user(makeUser(id: "new-u1", content: "Newer"))],
        rootMessageId: "new-u1"
    )
    try await repo.save(oldSession, files: [])
    try await repo.save(newSession, files: [])

    let initialSummaries = try await repo.loadSummaries()
    try checkEqual(initialSummaries.map(\.id), [newId, oldId], "Unpinned sessions sort newest-first")

    try await repo.setPinned(oldId, pinned: true)
    let afterPinSummaries = try await repo.loadSummaries()
    try checkEqual(afterPinSummaries.map(\.id), [oldId, newId], "Pinned older session must sort before newer unpinned session")
    let reloadedOld = try await repo.loadSession(oldId)
    try checkEqual(reloadedOld?.pinned, true, "setPinned must persist pinned = true inside stored Session")

    // 3. ChatStore.togglePin updates ordering and persists across reload; unpin restores chronological order.
    let suite = "ds-pinned-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    try checkEqual(store.sessions.map(\.id), [oldId, newId])
    try checkEqual(store.sessions.first?.pinned, true)

    store.select(oldId)
    try await Task.sleep(for: .milliseconds(30))
    try checkEqual(store.lastActiveSession?.pinned, true, "ensureLoaded must preserve pinned flag on activeSession")

    store.togglePin(oldId)
    try await Task.sleep(for: .milliseconds(60))
    try checkEqual(store.sessions.map(\.id), [newId, oldId], "Unpinning must restore updatedAt descending order")
    try checkEqual(store.sessions.first(where: { $0.id == oldId })?.pinned, false)
    let reloadedUnpinned = try await repo.loadSession(oldId)
    try checkEqual(reloadedUnpinned?.pinned, false, "togglePin must persist unpin to repository")
}

@MainActor
private func testChatStoreSerializedMutationsRollbackAndBackgroundFlush() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-controlled-repo-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = ControlledSessionRepository(root: tempDir)
    let firstId = "session-first"
    let secondId = "session-second"
    let firstSession = Session(
        id: firstId,
        title: "Original First",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(makeUser(id: "c-u1", content: "First"))],
        rootMessageId: "c-u1"
    )
    let secondSession = Session(
        id: secondId,
        title: "Newer Second",
        createdAt: Date(timeIntervalSince1970: 1_700_000_200),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
        messages: [.user(makeUser(id: "c-u2", content: "Second"))],
        rootMessageId: "c-u2"
    )
    try await repo.save(firstSession, files: [])
    try await repo.save(secondSession, files: [])

    let suite = "ds-controlled-settings-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let toast = MockToast()
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: toast
    )
    await store.initialize()
    try checkEqual(store.sessions.map(\.id), [secondId, firstId])

    // 1. Failing uncached rename rolls back title and shows an error toast.
    await repo.setBehavior(failRename: true)
    store.rename(firstId, title: "Should Revert")
    try checkEqual(store.sessions.first(where: { $0.id == firstId })?.title, "Should Revert")
    try await Task.sleep(for: .milliseconds(50))
    try checkEqual(store.sessions.first(where: { $0.id == firstId })?.title, "Original First", "Failed uncached rename must revert title")
    try check(toast.shown.last?.1 == .error, "Failed uncached rename must surface an error toast")

    // 2. Failing uncached togglePin rolls back pinned flag + sort order and shows an error toast.
    let toastCountBeforePin = toast.shown.count
    await repo.setBehavior(failRename: false, failSetPinned: true)
    store.togglePin(firstId)
    try checkEqual(store.sessions.map(\.id), [firstId, secondId])
    try await Task.sleep(for: .milliseconds(50))
    try checkEqual(store.sessions.first(where: { $0.id == firstId })?.pinned, false, "Failed uncached pin must revert pinned flag")
    try checkEqual(store.sessions.map(\.id), [secondId, firstId], "Failed uncached pin must restore sort order")
    try check(toast.shown.count == toastCountBeforePin + 1 && toast.shown.last?.1 == .error, "Failed uncached pin must surface an error toast")

    // 3. flushAllForBackground commits pending soft deletes and awaits in-flight uncached mutations before returning.
    await repo.setBehavior(saveDelayMs: 60, failRename: false, failSetPinned: false)
    store.togglePin(firstId)
    store.softDelete(secondId, commitDelay: .seconds(30))
    await store.flushAllForBackground()

    let persistedFirst = try await repo.loadSession(firstId)
    let persistedSecond = try await repo.loadSession(secondId)
    try checkEqual(persistedFirst?.pinned, true, "flushAllForBackground must await active serialized pin write")
    try check(persistedSecond == nil, "flushAllForBackground must commit pending soft deletion immediately")
}

@MainActor
private func testSessionSearchIndexAndFullTextSearch() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-search-fts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    // 1. Pre-populate repository on disk WITHOUT touching search index to verify lazy backfill.
    let s1Id = "search-s1"
    let s1u1 = makeUser(id: "s1-u1", content: "解释一下狭义相对论里的质能等价。")
    let s1a1 = makeAssistant(id: "s1-a1", text: "质能公式为 E = mc^2，说明质量和能量内在统一。", parentId: s1u1.id)
    var s1u1Linked = s1u1
    s1u1Linked.selectedChildId = s1a1.id
    let session1 = Session(
        id: s1Id,
        title: "物理公式回顾",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(s1u1Linked), .assistant(s1a1)],
        rootMessageId: s1u1Linked.id
    )

    // Session 2 has two branches under u2: main branch a2Main, alternate branch a2Alt containing "ResponseCache"
    let s2Id = "search-s2"
    let s2u1 = makeUser(id: "s2-u1", content: "如何用 Swift 6 actor 设计缓存？")
    let s2aAlt = makeAssistant(id: "s2-a-alt", text: "旧版本里我写过 ResponseCache 的初步草稿。", parentId: s2u1.id)
    let s2aMain = makeAssistant(id: "s2-a-main", text: "推荐使用隔离状态与 async/await。", parentId: s2u1.id)
    var s2u1Linked = s2u1
    s2u1Linked.selectedChildId = s2aMain.id
    let session2 = Session(
        id: s2Id,
        title: "Swift 并发设计",
        createdAt: Date(timeIntervalSince1970: 1_700_000_200),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
        messages: [.user(s2u1Linked), .assistant(s2aAlt), .assistant(s2aMain)],
        rootMessageId: s2u1Linked.id
    )

    let repo = SessionRepository(root: tempDir)
    try await repo.save(session1, files: [])
    try await repo.save(session2, files: [])

    // 2. Backfill + FTS5 3+ char trigram & 1-2 char LIKE fallback queries
    let singleCharHits = try await repo.searchSessions(query: "量")
    try checkEqual(singleCharHits.map(\.sessionId), [s1Id], "1-char CJK query must match message body")
    try checkEqual(singleCharHits.first?.messageId, s1a1.id)
    try check(singleCharHits.first?.snippet.contains("量") == true, "Snippet must contain matched single char")

    let twoCharHits = try await repo.searchSessions(query: "相对")
    try checkEqual(twoCharHits.map(\.sessionId), [s1Id], "2-char CJK query must match message body")

    let trigramHits = try await repo.searchSessions(query: "质能等")
    try checkEqual(trigramHits.map(\.sessionId), [s1Id], "3-char trigram query must match message body")

    let englishHits = try await repo.searchSessions(query: "responsecache")
    try checkEqual(englishHits.map(\.sessionId), [s2Id], "Case-insensitive English query must match alternate branch message")
    try checkEqual(englishHits.first?.messageId, s2aAlt.id)

    let multiTermHits = try await repo.searchSessions(query: "Swift 并发")
    try checkEqual(multiTermHits.map(\.sessionId), [s2Id], "Mixed Latin + CJK multi-term query must match title")
    try checkEqual(multiTermHits.first?.isTitleMatch, true)

    // 3. Incremental rename / save / delete sync
    try await repo.rename(s1Id, title: "爱因斯坦手记")
    let afterRenameOld = try await repo.searchSessions(query: "物理公式回顾")
    try check(afterRenameOld.isEmpty, "Renamed session must remove old title from search index")
    let afterRenameNew = try await repo.searchSessions(query: "爱因斯坦")
    try checkEqual(afterRenameNew.map(\.sessionId), [s1Id], "Renamed session must be searchable by new title")

    // 4. Branches.reveal + ChatStore.select(_, focusingMessage:) switches to alternate branch containing match
    let suite = "ds-search-store-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    store.updateSearchQuery("ResponseCache", debounce: .zero)
    try await Task.sleep(for: .milliseconds(50))
    try checkEqual(store.searchResultIds, [s2Id])
    let targetMsgId = store.searchHits[s2Id]?.messageId
    try checkEqual(targetMsgId, s2aAlt.id)

    store.select(s2Id, focusingMessage: targetMsgId)
    try await Task.sleep(for: .milliseconds(60))
    let visibleIds = store.derivedView(for: s2Id)?.path.map(\.id) ?? []
    try check(visibleIds.contains(s2aAlt.id), "select(_:focusingMessage:) must reveal alternate branch message")

    // 5. Deleting session removes from search index; replaceAll re-indexes atomically without stale WAL/FD
    _ = await store.delete(s1Id)
    let afterDeleteHits = try await repo.searchSessions(query: "爱因斯坦")
    try check(afterDeleteHits.isEmpty, "Deleted session must be removed from search index")

    let replacement = Session(
        id: "search-s3",
        title: "全新知识库",
        createdAt: Date(timeIntervalSince1970: 1_700_001_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_001_100),
        messages: [.user(makeUser(id: "s3-u1", content: "验证 replaceAll 后的 SQLite 索引重建"))],
        rootMessageId: "s3-u1"
    )
    _ = try await store.replaceHistory(sessions: [replacement], files: [])
    let afterReplaceOld = try await repo.searchSessions(query: "ResponseCache")
    let afterReplaceNew = try await repo.searchSessions(query: "重建")
    try check(afterReplaceOld.isEmpty, "replaceHistory must clear prior index rows")
    try checkEqual(afterReplaceNew.map(\.sessionId), ["search-s3"], "replaceHistory must populate fresh index rows")
}

@MainActor
private func testAPIProfileMigrationIsolationAndSwitching() throws {
    let suite = "io.github.wildchiken.vitro.profiles.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    // 1. Seed legacy UserDefaults + Keychain entries before initializing AppSettings
    defaults.set("https://legacy.proxy.example/anthropic", forKey: "chat-demo:api-base-url")
    defaults.set("deepseek-reasoner", forKey: "chat-demo:model")
    let keychain = InMemoryKeychainStore(["chat-demo:api-key": "sk-legacy-default"])

    let settings = AppSettings(defaults: defaults, keychain: keychain)
    try checkEqual(settings.profiles.count, 1, "Legacy state must migrate into one default profile")
    try checkEqual(settings.activeProfile.id, AppSettings.defaultProfileId)
    try checkEqual(settings.activeProfile.baseURL, "https://legacy.proxy.example/anthropic")
    try checkEqual(settings.activeProfile.model, "deepseek-reasoner")
    try checkEqual(settings.apiKey, "sk-legacy-default")
    try check(settings.hasAPIKey(for: AppSettings.defaultProfileId), "Default profile should preserve migrated API key")

    // 2. Add a second profile with isolated Keychain secret, endpoint, and model
    let workProfile = settings.addProfile(
        name: "Work Gateway",
        baseURL: "https://work.gateway.example/v1",
        model: "deepseek-v4-pro",
        apiKey: "sk-work-999"
    )
    try checkEqual(settings.profiles.count, 2)
    try checkEqual(settings.activeProfileId, workProfile.id)
    try checkEqual(settings.apiKey, "sk-work-999")
    try checkEqual(settings.apiBaseURL, "https://work.gateway.example/v1")
    try checkEqual(settings.resolvedModel, "deepseek-v4-pro")

    // Legacy key must remain intact inside default profile's keychain slot
    try checkEqual(keychain.get(account: "chat-demo:api-key"), "sk-legacy-default")
    try checkEqual(keychain.get(account: AppSettings.keychainAccount(for: workProfile.id)), "sk-work-999")

    // 3. Switching back restores default profile values seamlessly & persists across re-init
    settings.selectProfile(AppSettings.defaultProfileId)
    try checkEqual(settings.apiKey, "sk-legacy-default")
    try checkEqual(settings.resolvedModel, "deepseek-flash", "Retired deepseek-reasoner must resolve to deepseek-flash")

    let reloaded = AppSettings(defaults: defaults, keychain: keychain)
    try checkEqual(reloaded.profiles.count, 2)
    try checkEqual(reloaded.activeProfileId, AppSettings.defaultProfileId)
    try checkEqual(reloaded.apiKey, "sk-legacy-default")

    // 4. Deleting active secondary profile wipes its keychain key and falls back; last profile cannot be deleted
    reloaded.selectProfile(workProfile.id)
    let deletedWork = reloaded.deleteProfile(workProfile.id)
    try check(deletedWork, "Deleting secondary profile must succeed")
    try check(keychain.get(account: AppSettings.keychainAccount(for: workProfile.id)) == nil, "Deleting profile must remove its keychain entry")
    try checkEqual(reloaded.activeProfileId, AppSettings.defaultProfileId, "Deleting active profile must fall back to remaining profile")
    try check(!reloaded.deleteProfile(AppSettings.defaultProfileId), "Cannot delete the last remaining profile")
}

@MainActor
private func testSystemPromptCompositionInStreamRequest() async throws {
    try checkEqual(
        ReplyLogic.composedSystemPrompt(custom: "   \n  "),
        ReplyLogic.systemPrompt,
        "Blank custom prompt must leave base system prompt unchanged"
    )
    let composed = ReplyLogic.composedSystemPrompt(custom: "Always show big-O complexity.")
    try check(composed.hasPrefix(ReplyLogic.systemPrompt), "Composed prompt must retain base assistant prompt prefix")
    try check(composed.contains("Always show big-O complexity."), "Composed prompt must append custom prompt")

    let suite = "io.github.wildchiken.vitro.sysprompt.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.customSystemPrompt = "Respond strictly in crisp engineering prose."

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-sysprompt-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let repo = SessionRepository(root: tempDir)
    let drafts = MockDrafts()
    drafts.queued[nil] = PreparedDraft(text: "Review this actor", files: [])

    final class CapturedRequestBox: @unchecked Sendable {
        var system: String?
    }
    let captured = CapturedRequestBox()
    let client = MockDeepSeekClient { body in
        captured.system = body.system
        return AsyncThrowingStream { continuation in
            continuation.yield(.messageStart(id: "sp-msg-1", usage: nil))
            continuation.yield(.contentBlockStart(index: 0, block: .text("OK", citations: nil)))
            continuation.yield(.contentBlockStop(index: 0))
            continuation.yield(.messageDelta(stopReason: .endTurn, title: "Actor Review", usage: nil))
            continuation.yield(.messageStop)
            continuation.finish()
        }
    }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    try check(store.send(from: nil), "send(from: nil) must enqueue request")
    try await Task.sleep(for: .milliseconds(80))
    try check(captured.system?.contains("Respond strictly in crisp engineering prose.") == true,
              "ChatStore must send composed custom system prompt inside CreateMessageRequest.system")
}

private func testDraftPersistenceRoundTripAndCleanup() throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-draft-persist-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let draftsURL = tempDir.appendingPathComponent("drafts.json")
    let persistence = DraftPersistence(fileURL: draftsURL)

    // 1. Empty directory loads as empty dictionary
    try check(persistence.load().isEmpty, "Missing drafts.json must return empty map")

    // 2. Saving non-empty and blank entries trims blank entries automatically
    persistence.save([
        "__new__": "未发送的新对话长文草稿",
        "session-42": "继续补充 Swift 单元测试",
        "blank-entry": "   \n\t  "
    ])
    try check(FileManager.default.fileExists(atPath: draftsURL.path), "Non-empty drafts must create drafts.json")
    let reloaded = persistence.load()
    try checkEqual(reloaded["__new__"], "未发送的新对话长文草稿")
    try checkEqual(reloaded["session-42"], "继续补充 Swift 单元测试")
    try check(reloaded["blank-entry"] == nil, "Blank draft entries must not persist")

    // 3. Clearing all drafts removes drafts.json cleanly
    persistence.save([:])
    try check(!FileManager.default.fileExists(atPath: draftsURL.path), "Saving empty map must delete drafts.json")
}

@MainActor
private func testSessionSystemPromptOverrideAndExportBuilder() async throws {
    // 1. Legacy Session JSON without `systemPrompt` decodes cleanly as nil
    let u = makeUser(id: "sp-o-u1", content: "Explain A* vs Dijkstra")
    let a = makeAssistant(id: "sp-o-a1", text: "Here is `#include <vector>` & **A***.\n\n```swift\nlet x = 1 < 2\n```", parentId: u.id)
    var linkedU = u
    linkedU.selectedChildId = a.id
    let rawSession = Session(
        id: "sp-override-session",
        title: "Path/Finding: 2026 <Guide>",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(linkedU), .assistant(a)],
        rootMessageId: linkedU.id,
        pinned: false,
        systemPrompt: nil
    )
    let encodedObj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rawSession)) as? [String: Any]
    var stripped = encodedObj ?? [:]
    stripped.removeValue(forKey: "systemPrompt")
    let legacyData = try JSONSerialization.data(withJSONObject: stripped)
    let legacyDecoded = try JSONDecoder().decode(Session.self, from: legacyData)
    try check(legacyDecoded.systemPrompt == nil, "Legacy Session JSON without systemPrompt key must decode as nil")

    // 2. Per-session systemPrompt overrides global customSystemPrompt in ChatStore requests (including "" to suppress global)
    let suite = "io.github.wildchiken.vitro.sessionprompt.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.customSystemPrompt = "Global Prompt Marker"

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-sessionprompt-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let repo = SessionRepository(root: tempDir)
    try await repo.save(rawSession, files: [])

    final class SystemCapture: @unchecked Sendable { var systems: [String] = [] }
    let captured = SystemCapture()
    let client = MockDeepSeekClient { body in
        captured.systems.append(body.system)
        return AsyncThrowingStream { c in
            c.yield(.messageStart(id: "sp-m", usage: nil))
            c.yield(.contentBlockStart(index: 0, block: .text("OK", citations: nil)))
            c.yield(.contentBlockStop(index: 0))
            c.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
            c.yield(.messageStop)
            c.finish()
        }
    }
    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    store.select(rawSession.id)
    try await Task.sleep(for: .milliseconds(50))

    // Override with session-specific prompt
    store.setSessionSystemPrompt(rawSession.id, prompt: "Session Local Persona")
    drafts.queued[rawSession.id] = PreparedDraft(text: "Turn 2", files: [])
    try check(store.send(from: rawSession.id), "send with session override must start stream")
    try await Task.sleep(for: .milliseconds(60))
    try check(captured.systems.last?.contains("Session Local Persona") == true,
              "Session override system prompt must be sent in CreateMessageRequest.system")
    try check(captured.systems.last?.contains("Global Prompt Marker") == false,
              "Session override must replace global customSystemPrompt")

    // Empty-string override explicitly suppresses global prompt
    store.setSessionSystemPrompt(rawSession.id, prompt: "")
    drafts.queued[rawSession.id] = PreparedDraft(text: "Turn 3", files: [])
    try check(store.send(from: rawSession.id), "send with empty-string session override must start stream")
    try await Task.sleep(for: .milliseconds(60))
    try checkEqual(captured.systems.last, ReplyLogic.systemPrompt,
                   "Empty-string session override must suppress global custom prompt cleanly")

    // 3. ConversationExportBuilder filename sanitization, Markdown export, and HTML escaping
    let filename = ConversationExportBuilder.sanitizedFilename(title: rawSession.title, ext: "pdf")
    try check(!filename.contains("/") && !filename.contains(":") && !filename.contains("<") && filename.hasSuffix(".pdf"),
              "Sanitized export filename must strip unsafe path characters")
    let md = ConversationExportBuilder.markdownDocument(for: rawSession, locale: .zhCN)
    try check(md?.contains("# Path/Finding: 2026 <Guide>") == true && md?.contains("## 用户") == true,
              "Markdown export must preserve title and localized role heading")
    let html = ConversationExportBuilder.editorialHTML(for: rawSession, locale: .enUS)
    try check(html?.contains("let x = 1 &lt; 2") == true && html?.contains("&lt;Guide&gt;") == true,
              "Editorial HTML export must escape HTML special characters safely")
}

private func testDeepLinkParsing() throws {
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://new")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: false)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "Vitro://new?voice=1")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: true)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://share?id=handoff-v1")!),
        .share(handoffId: "handoff-v1")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://session/abc-123?message=msg-9")!),
        .openSession(id: "abc-123", messageId: "msg-9")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "vitro://settings")!),
        .openSettings
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://new")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: false)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://new?voice=1")!),
        .newChat(prompt: nil, thinking: nil, search: nil, startVoice: true)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "DeepSeekChat://new?prompt=Hello%20World&thinking=true&search=0")!),
        .newChat(prompt: "Hello World", thinking: true, search: false, startVoice: false)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://share?id=handoff-1")!),
        .share(handoffId: "handoff-1")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://share/handoff-2")!),
        .share(handoffId: "handoff-2")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://session/abc-123?message=msg-9")!),
        .openSession(id: "abc-123", messageId: "msg-9")
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://session/abc-123")!),
        .openSession(id: "abc-123", messageId: nil)
    )
    try checkEqual(
        DeepLink.parse(URL(string: "deepseekchat://settings")!),
        .openSettings
    )
    try check(DeepLink.parse(URL(string: "https://deepseek.com/new")!) == nil,
              "Non-supported URL schemes must be rejected")
    try check(DeepLink.parse(URL(string: "vitro://session/")!) == nil,
              "Session deep link without an id must return nil")
    try check(DeepLink.parse(URL(string: "vitro://unknown")!) == nil,
              "Unknown hosts must return nil")
}

private func testSessionRepositorySpotlightHooks() async throws {
    actor SpySpotlight: SpotlightIndexing {
        enum Event: Equatable {
            case indexed(String)
            case renamed(String, String)
            case removed(String)
            case reindexed([String])
        }
        var events: [Event] = []
        func index(_ session: Session) async { events.append(.indexed(session.id)) }
        func updateTitle(sessionId: String, title: String) async { events.append(.renamed(sessionId, title)) }
        func remove(sessionId: String) async { events.append(.removed(sessionId)) }
        func reindexAll(_ sessions: [Session]) async { events.append(.reindexed(sessions.map(\.id))) }
    }

    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-spotlight-hooks-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let spy = SpySpotlight()
    let repo = SessionRepository(root: tempDir, spotlight: spy)
    let session = Session(
        id: "spot-1",
        title: "Spotlight Title",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [.user(makeUser(id: "sp-u1", content: "Hello Spotlight"))],
        rootMessageId: "sp-u1"
    )
    try await repo.save(session, files: [])
    try await repo.rename("spot-1", title: "Renamed Spotlight")
    try await repo.delete("spot-1")
    _ = try await repo.replaceAll(sessions: [session], files: [])

    let recorded = await spy.events
    try checkEqual(recorded, [
        .indexed("spot-1"),
        .renamed("spot-1", "Renamed Spotlight"),
        .removed("spot-1"),
        .reindexed(["spot-1"])
    ], "SessionRepository must mirror save/rename/delete/replaceAll to SpotlightIndexing")
}

@MainActor
private func testSoftDeleteDuringStreamingAndUndoPreservesContent() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-softdelete-stream-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let suite = "ds-sd-stream-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    let drafts = MockDrafts()
    drafts.queued[nil] = PreparedDraft(text: "Keep streamed reply on undo", files: [])

    let client = MockDeepSeekClient { _ in
        AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "sd-msg-1", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .text("First chunk ", citations: nil)))
                try? await Task.sleep(for: .milliseconds(20))
                continuation.yield(.contentBlockDelta(index: 0, delta: .text("and unflushed delta")))
                // Hold stream open so the session is actively streaming when softDelete runs.
                try? await Task.sleep(for: .seconds(10))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()

    try check(store.send(from: nil), "send(from: nil) must start streaming session")
    let sid: String = try checkNotNil(store.lastActiveSessionId)
    try await Task.sleep(for: .milliseconds(45))
    try check(store.isStreaming(sid), "Session must be actively streaming before softDelete")

    store.softDelete(sid, commitDelay: .seconds(5))
    try check(!store.sessions.contains(where: { $0.id == sid }), "softDelete must hide session immediately")
    try check(!store.isStreaming(sid), "softDelete must stop active stream indicator")

    store.undoDelete()
    await store.flushAllForBackground()

    try check(store.sessions.contains(where: { $0.id == sid }), "undoDelete must restore deleted session")
    try checkEqual(store.lastActiveSessionId, sid)
    try check(!store.isStreaming(sid), "Restored session must be settled, not streaming")

    let cached: Session = try checkNotNil(store.session(sid))
    let cachedReply = Branches.visibleMessages(cached).compactMap(\.assistant).last
    try checkEqual(cachedReply?.status, .stopped, "Restored streaming reply must settle to .stopped")
    try checkEqual(cachedReply?.replyText, "First chunk and unflushed delta",
                   "In-memory restored session must preserve streamed deltas before softDelete")

    let persisted = try await repo.loadSession(sid)
    let persistedReply = persisted.flatMap { Branches.visibleMessages($0).compactMap(\.assistant).last }
    try checkEqual(persistedReply?.replyText, "First chunk and unflushed delta",
                   "On-disk restored session must persist salvaged streamed deltas")
}

@MainActor
private func testPerSessionModelThinkingSearchIsolationAndRetryOverride() async throws {
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("ds-persession-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let repo = SessionRepository(root: tempDir)
    let suite = "ds-persession-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.model = "deepseek-flash"
    settings.thinking = false
    settings.search = false

    final class RequestLogBox: @unchecked Sendable {
        private let lock = NSLock()
        var requests: [CreateMessageRequest] = []
        func append(_ req: CreateMessageRequest) {
            lock.lock(); defer { lock.unlock() }
            requests.append(req)
        }
    }
    let requestLog = RequestLogBox()
    let client = MockDeepSeekClient { body in
        requestLog.append(body)
        return AsyncThrowingStream<MessageStreamEvent, Error> { continuation in
            continuation.yield(.messageStart(id: "ps-\(UUID().uuidString)", usage: nil))
            continuation.yield(.contentBlockStart(index: 0, block: .text("Reply with \(body.model)", citations: nil)))
            continuation.yield(.contentBlockStop(index: 0))
            continuation.yield(.messageDelta(stopReason: .endTurn, title: "Session", usage: nil))
            continuation.yield(.messageStop)
            continuation.finish()
        }
    }

    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()

    // 1. Create Session A and Session B inheriting global defaults
    drafts.queued[nil] = PreparedDraft(text: "Hello A", files: [])
    try check(store.send(from: nil), "send Session A")
    let sidA: String = try checkNotNil(store.lastActiveSessionId)
    try await Task.sleep(for: .milliseconds(50))

    store.newChat()
    drafts.queued[nil] = PreparedDraft(text: "Hello B", files: [])
    try check(store.send(from: nil), "send Session B")
    let sidB: String = try checkNotNil(store.lastActiveSessionId)
    try await Task.sleep(for: .milliseconds(50))

    // 2. Mutate Session A model/thinking/search; Session B and global settings must stay untouched
    store.setSessionModel(sidA, model: "deepseek-v4-pro")
    store.setSessionThinking(sidA, enabled: true)
    store.setSessionSearch(sidA, enabled: true)

    try checkEqual(store.resolvedModel(for: sidA), "deepseek-v4-pro")
    try checkEqual(store.resolvedThinking(for: sidA), true)
    try checkEqual(store.resolvedSearch(for: sidA), true)
    try checkEqual(store.resolvedModel(for: sidB), "deepseek-flash")
    try checkEqual(store.resolvedThinking(for: sidB), false)
    try checkEqual(store.resolvedSearch(for: sidB), false)
    try checkEqual(settings.resolvedModel, "deepseek-flash")
    try checkEqual(settings.thinking, false)
    try checkEqual(settings.search, false)

    // 3. Follow-up turn in Session A uses Session A's overrides
    drafts.queued[sidA] = PreparedDraft(text: "Follow-up A", files: [])
    try check(store.send(from: sidA), "send follow-up A")
    try await Task.sleep(for: .milliseconds(50))

    try checkEqual(requestLog.requests.count, 3)
    try checkEqual(requestLog.requests[2].model, "deepseek-v4-pro")
    try checkEqual(requestLog.requests[2].thinking.type, "enabled")
    try check(requestLog.requests[2].tools.contains { $0.name == "deepseek_web_search" },
              "Session A search override must include web search tool")

    // 4. Retry with another model overrides only that reply without mutating Session A's model
    let lastAssistantId: String = try checkNotNil(Branches.visibleMessages(store.session(sidA)!).last?.id)
    store.regenerate(sidA, messageId: lastAssistantId, overrideModel: "deepseek-flash")
    try await Task.sleep(for: .milliseconds(50))

    try checkEqual(requestLog.requests.count, 4)
    try checkEqual(requestLog.requests[3].model, "deepseek-flash")
    try checkEqual(store.resolvedModel(for: sidA), "deepseek-v4-pro",
                   "Temporary overrideModel retry must not overwrite session default model")

    await store.flushAllForBackground()
    let reloadedA = try await repo.loadSession(sidA)
    try checkEqual(reloadedA?.model, "deepseek-v4-pro")
    try checkEqual(reloadedA?.thinking, true)
    try checkEqual(reloadedA?.search, true)
}

@MainActor
private func testLegacySessionSwitchesFallbackAndOverride() async throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-legacy-switches-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Decode legacy JSON without session-level model/thinking/search fields.
    let legacyJSON = """
    {
      "id": "legacy-s1",
      "title": "旧对话",
      "createdAt": 1700000000000,
      "updatedAt": 1700000100000,
      "rootMessageId": "u-1",
      "messages": [
        {
          "user": {
            "_0": {
              "id": "u-1",
              "content": "旧问题",
              "files": [],
              "createdAt": 1700000000000,
              "selectedChildId": "a-1"
            }
          }
        },
        {
          "assistant": {
            "_0": {
              "id": "a-1",
              "createdAt": 1700000010000,
              "model": "deepseek-reasoner",
              "thinking": true,
              "search": true,
              "prefix": true,
              "status": "done",
              "blocks": [],
              "parentId": "u-1"
            }
          }
        }
      ]
    }
    """
    let legacySession = try JSONDecoder().decode(Session.self, from: Data(legacyJSON.utf8))
    try checkEqual(legacySession.model, nil)
    try checkEqual(legacySession.thinking, nil)
    try checkEqual(legacySession.search, nil)

    // Block-only legacy session (no thinking/search booleans recorded, inferred from blocks)
    let blockOnlySession = Session(
        id: "legacy-s2",
        title: "仅块推断",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_050),
        messages: [
            .user(UserMessage(id: "bu-1", content: "Q", files: [], createdAt: Date(timeIntervalSince1970: 1_700_000_000), parentId: nil, selectedChildId: "ba-1")),
            .assistant(AssistantMessage(
                id: "ba-1",
                createdAt: Date(timeIntervalSince1970: 1_700_000_005),
                model: nil,
                thinking: nil,
                search: nil,
                prefix: true,
                status: .done,
                blocks: [
                    .thinking(ThinkingPart(thinking: "推演")),
                    .serverToolUse(ServerToolUseBlock(id: "tool-1", name: "deepseek_web_search", input: .search(query: "q", queries: ["q"]), kind: .search)),
                    .text(TextPart(text: "A"))
                ],
                stopReason: .endTurn,
                parentId: "bu-1"
            ))
        ],
        rootMessageId: "bu-1"
    )
    try await repo.save(legacySession)
    try await repo.save(blockOnlySession)

    let suite = "deepseek.test.legacy.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))
    settings.model = "deepseek-flash"
    settings.thinking = false
    settings.search = false

    final class RequestLog: @unchecked Sendable {
        private let lock = NSLock()
        var bodies: [CreateMessageRequest] = []
        func push(_ body: CreateMessageRequest) { lock.lock(); defer { lock.unlock() }; bodies.append(body) }
    }
    let log = RequestLog()
    let client = MockDeepSeekClient { body in
        log.push(body)
        return AsyncThrowingStream<MessageStreamEvent, Error> { continuation in
            continuation.yield(.messageStart(id: "m-\(UUID().uuidString)", usage: nil))
            continuation.yield(.contentBlockStart(index: 0, block: .text("OK", citations: nil)))
            continuation.yield(.contentBlockStop(index: 0))
            continuation.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
            continuation.yield(.messageStop)
            continuation.finish()
        }
    }
    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast()
    )
    await store.initialize()
    store.select("legacy-s1")
    for _ in 0..<25 where store.session("legacy-s1") == nil {
        try await Task.sleep(for: .milliseconds(20))
    }

    try checkEqual(store.resolvedModel(for: "legacy-s1"), "deepseek-flash", "Legacy deepseek-reasoner sessions continue on deepseek-flash")
    try checkEqual(store.resolvedThinking(for: "legacy-s1"), true)
    try checkEqual(store.resolvedSearch(for: "legacy-s1"), true)

    store.select("legacy-s2")
    for _ in 0..<25 where store.session("legacy-s2") == nil {
        try await Task.sleep(for: .milliseconds(20))
    }
    try checkEqual(store.resolvedThinking(for: "legacy-s2"), true)
    try checkEqual(store.resolvedSearch(for: "legacy-s2"), true)

    // 2. Follow-up question inherits legacy thinking/search switches automatically.
    drafts.queued["legacy-s1"] = PreparedDraft(text: "继续分析", files: [])
    try check(store.sendReturningSessionId(from: "legacy-s1") == "legacy-s1", "send follow-up in legacy session")
    try await Task.sleep(for: .milliseconds(60))

    try checkEqual(log.bodies.count, 1)
    try checkEqual(log.bodies[0].model, "deepseek-flash")
    try checkEqual(log.bodies[0].thinking.type, "enabled")
    try checkEqual(log.bodies[0].outputConfig?.effort, "high", "DeepThink requests carry the default effort")
    try check(log.bodies[0].tools.contains { $0.name == "deepseek_web_search" }, "legacy search switch must persist into request tools")

    // 3. Explicit toggle off overrides fallback without leaking into other chats.
    store.setSessionThinking("legacy-s1", enabled: false)
    try checkEqual(store.resolvedThinking(for: "legacy-s1"), false)
    try checkEqual(store.resolvedThinking(for: "legacy-s2"), true)
}

private func testTypographyMetricsMathPlaceholderAndCitationPunctuation() throws {
    let emc2 = MathPlaceholderMetrics.inlineFootprint(latex: "E = mc^2", fontSize: 16.5)
    try check(emc2.width >= 62.0, "E = mc^2 placeholder width should match/slightly exceed KaTeX width (~65pt), got \(emc2.width)")
    try check(emc2.height >= 20.0, "E = mc^2 placeholder height should fit body inline line height")

    let frac = MathPlaceholderMetrics.inlineFootprint(latex: "\\frac{a+b}{c+d}", fontSize: 16.5)
    let single = MathPlaceholderMetrics.inlineFootprint(latex: "c", fontSize: 16.5)
    try check(frac.width > single.width, "Fraction placeholder should be wider than single symbol")

    let ax3 = MathPlaceholderMetrics.inlineFootprint(latex: "E = mc^2", fontSize: 32.0)
    try check(ax3.width > emc2.width * 1.4, "Placeholder must scale proportionally with Dynamic Type font size")

    // Tight CJK & Western punctuation right after citation badges must receive zero extra space
    for punct in ["，其中", "。下一句", "、第二点", "；另外", "：说明", "）结束", ", next", ". Next"] {
        try check(!CitationTypography.needsTrailingSpace(before: punct), "Should NOT insert space before '\(punct)'")
    }
    try check(!CitationTypography.needsTrailingSpace(before: " 已有空格"), "Should NOT double space when text starts with whitespace")
    try check(CitationTypography.needsTrailingSpace(before: "其中"), "Should separate citation pill from following character")
    try check(CitationTypography.needsTrailingSpace(before: "where"), "Should separate citation pill from following word")
}

@MainActor
private final class MockBackgroundCoordinator: BackgroundGenerationCoordinating {
    var isApplicationActive = true
    var begun: [String] = []
    var ended: [String] = []
    var handlers: [String: @MainActor () -> Void] = [:]
    var completed: [(sessionId: String, title: String, preview: String)] = []
    var interrupted: [(sessionId: String, title: String)] = []

    func beginGeneration(sessionId: String, onExpire: @escaping @MainActor () -> Void) {
        begun.append(sessionId)
        handlers[sessionId] = onExpire
    }

    func endGeneration(sessionId: String) {
        ended.append(sessionId)
        handlers.removeValue(forKey: sessionId)
    }

    func notifyGenerationCompleted(sessionId: String, sessionTitle: String, preview: String) {
        completed.append((sessionId, sessionTitle, preview))
    }

    func notifyGenerationInterrupted(sessionId: String, sessionTitle: String) {
        interrupted.append((sessionId, sessionTitle))
    }

    func triggerExpiration(for sessionId: String) {
        handlers[sessionId]?()
    }
}

@MainActor
private func testBackgroundGenerationNotificationAndInterruptionContinue() async throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-bg-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    // 1. Seed legacy index.json entry lacking lastPreview to verify lazy backfill + Markdown stripping.
    var bgUser = makeUser(id: "bg-u1", content: "测试问题")
    bgUser.selectedChildId = "bg-a1"
    let backfilledSession = Session(
        id: "bg-legacy",
        title: "Markdown 摘要回填",
        createdAt: Date(timeIntervalSince1970: 1_700_000_000),
        updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
        messages: [
            .user(bgUser),
            .assistant(makeAssistant(
                id: "bg-a1",
                text: "## 结论\n参考 **公式** `Actor` [citation:1] 与 [链接](https://deepseek.com)。",
                parentId: "bg-u1"
            ))
        ],
        rootMessageId: "bg-u1"
    )
    try await repo.save(backfilledSession)
    let indexURL = dir.appendingPathComponent("index.json")
    let rawIndexJSON = """
    [{"fileIds":[],"summary":{"createdAt":1700000000000,"id":"bg-legacy","pinned":false,"title":"Markdown 摘要回填","updatedAt":1700000100000}}]
    """
    try Data(rawIndexJSON.utf8).write(to: indexURL, options: .atomic)
    let freshRepo = SessionRepository(root: dir)
    let loadedSummaries = try await freshRepo.loadSummaries()
    try checkEqual(loadedSummaries.count, 1)
    let previewText: String = try checkNotNil(loadedSummaries.first?.lastPreview)
    try check(previewText.contains("结论") && previewText.contains("Actor") && !previewText.contains("[citation:1]") && !previewText.contains("**"),
              "Summary preview must backfill and strip Markdown/citations cleanly, got: '\(previewText)'")

    let suite = "deepseek.test.bg.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))

    final class PhaseBox: @unchecked Sendable {
        private let lock = NSLock()
        var mode: Int = 0 // 0 = finish in background, 1 = hang until expired, 2 = continue cleanly
        func set(_ v: Int) { lock.lock(); defer { lock.unlock() }; mode = v }
        func get() -> Int { lock.lock(); defer { lock.unlock() }; return mode }
    }
    let phase = PhaseBox()
    let bgCoordinator = MockBackgroundCoordinator()
    let client = MockDeepSeekClient { _ in
        let currentMode = phase.get()
        return AsyncThrowingStream<MessageStreamEvent, Error> { continuation in
            let task = Task {
                continuation.yield(.messageStart(id: "bg-msg-\(UUID().uuidString)", usage: nil))
                if currentMode == 0 {
                    continuation.yield(.contentBlockStart(index: 0, block: .text("后台已完成回复", citations: nil)))
                    continuation.yield(.contentBlockStop(index: 0))
                    continuation.yield(.messageDelta(stopReason: .endTurn, title: "后台会话", usage: nil))
                    continuation.yield(.messageStop)
                    continuation.finish()
                } else if currentMode == 1 {
                    continuation.yield(.contentBlockStart(index: 0, block: .text("部分内容", citations: nil)))
                    try? await Task.sleep(for: .seconds(10))
                } else {
                    continuation.yield(.contentBlockStart(index: 0, block: .text("已经补全。", citations: nil)))
                    continuation.yield(.contentBlockStop(index: 0))
                    continuation.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
                    continuation.yield(.messageStop)
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    let drafts = MockDrafts()
    let store = ChatStore(
        client: client,
        repository: freshRepo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast(),
        backgroundCoordinator: bgCoordinator
    )
    await store.initialize()

    // 2. Background completion fires local notification with title + preview
    bgCoordinator.isApplicationActive = false
    drafts.queued[nil] = PreparedDraft(text: "后台提问", files: [])
    let sid1: String = try checkNotNil(store.sendReturningSessionId(from: nil))
    try await Task.sleep(for: .milliseconds(80))

    try checkEqual(bgCoordinator.completed.count, 1)
    try checkEqual(bgCoordinator.completed[0].sessionId, sid1)
    try checkEqual(bgCoordinator.completed[0].title, "后台会话")
    try checkEqual(bgCoordinator.completed[0].preview, "后台已完成回复")
    try check(bgCoordinator.ended.contains(sid1), "Background task must end cleanly")

    // 3. Background expiration sets interruptedByBackground = true + notifies + one-tap continue completes reply
    phase.set(1)
    store.newChat()
    drafts.queued[nil] = PreparedDraft(text: "长推理", files: [])
    let sid2: String = try checkNotNil(store.sendReturningSessionId(from: nil))
    try await Task.sleep(for: .milliseconds(80))
    bgCoordinator.triggerExpiration(for: sid2)
    try await Task.sleep(for: .milliseconds(80))

    try checkEqual(bgCoordinator.interrupted.count, 1)
    try checkEqual(bgCoordinator.interrupted[0].sessionId, sid2)
    let partialReply = Branches.visibleMessages(store.session(sid2)!).last!.assistant!
    try checkEqual(partialReply.status, .stopped)
    try checkEqual(partialReply.interruptedByBackground, true)
    try checkEqual(partialReply.replyText, "部分内容")

    bgCoordinator.isApplicationActive = true
    phase.set(2)
    store.continueReply(sid2, messageId: partialReply.id)
    try await Task.sleep(for: .milliseconds(80))

    let completedReply = Branches.visibleMessages(store.session(sid2)!).last!.assistant!
    try checkEqual(completedReply.status, .done)
    try checkEqual(completedReply.interruptedByBackground, nil)
    try checkEqual(completedReply.replyText, "部分内容已经补全。")
}

// MARK: - Suite 26: Multi-Window Routing, Per-Window Soft-Delete Toast & Notification Primer

@MainActor
private func testWindowRoutingPolicyNotificationPrimerAndPerWindowToast() async throws {
    let w1 = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    let w2 = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    let w3 = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    let t1 = Date(timeIntervalSince1970: 100)
    let t2 = Date(timeIntervalSince1970: 200)
    let t3 = Date(timeIntervalSince1970: 300)

    // 1. Notification tap prefers a window already showing that session (even if another window is active).
    let snapshots = [
        WindowSnapshot(windowId: w1, activeSessionId: "s-target", isActive: false, lastFocusedAt: t1),
        WindowSnapshot(windowId: w2, activeSessionId: "s-other", isActive: true, lastFocusedAt: t3),
    ]
    try checkEqual(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "s-target", among: snapshots),
        w1,
        "Notification must open inside the window already displaying the target session"
    )

    // 2. When no window displays the session, prefer the currently active / most-recently-focused single window.
    let snapshotsNoMatch = [
        WindowSnapshot(windowId: w1, activeSessionId: "s-a", isActive: false, lastFocusedAt: t1),
        WindowSnapshot(windowId: w2, activeSessionId: "s-b", isActive: true, lastFocusedAt: t2),
        WindowSnapshot(windowId: w3, activeSessionId: "s-c", isActive: false, lastFocusedAt: t3),
    ]
    try checkEqual(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "s-missing", among: snapshotsNoMatch),
        w2
    )
    try checkEqual(
        WindowRoutingPolicy.preferredWindowId(among: [
            WindowSnapshot(windowId: w1, activeSessionId: nil, isActive: false, lastFocusedAt: t1),
            WindowSnapshot(windowId: w3, activeSessionId: nil, isActive: false, lastFocusedAt: t3),
        ]),
        w3
    )

    // 3. Notification primer policy: never prompts without backgrounding during active generation; fires once after.
    var primer = NotificationPrimerPolicy()
    primer.markLeftDuringGeneration(hasActiveGeneration: false)
    try checkEqual(primer.evaluateForegroundReturn(needsPermissionUpgrade: true), false)
    primer.markLeftDuringGeneration(hasActiveGeneration: true)
    try checkEqual(primer.evaluateForegroundReturn(needsPermissionUpgrade: true), true)
    primer.markLeftDuringGeneration(hasActiveGeneration: true)
    try checkEqual(primer.evaluateForegroundReturn(needsPermissionUpgrade: true), false, "Primer must show at most once")

    // 4. Per-window softDelete routes toast & Undo strictly to the originating window toast.
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-wtoast-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    var sUser = makeUser(id: "wt-u1", content: "hi")
    sUser.selectedChildId = "wt-a1"
    let s = Session(
        id: "wt-s1",
        title: "Window 1 Chat",
        createdAt: Date(),
        updatedAt: Date(),
        messages: [.user(sUser), .assistant(makeAssistant(id: "wt-a1", text: "hello", parentId: "wt-u1"))],
        rootMessageId: "wt-u1"
    )
    try await repo.save(s)

    let suite = "deepseek.test.wt.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))

    let fallbackToast = MockToast()
    let win1Toast = MockToast()
    let win2Toast = MockToast()
    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: MockDrafts(),
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: fallbackToast,
        backgroundCoordinator: NoopBackgroundGenerationCoordinator()
    )
    await store.initialize()

    var undoCallbackFired = false
    store.softDelete("wt-s1", commitDelay: .seconds(5), toast: win1Toast) {
        undoCallbackFired = true
    }
    try checkEqual(win1Toast.shown.count, 1)
    try checkEqual(win2Toast.shown.count, 0)
    try checkEqual(fallbackToast.shown.count, 0, "Window-scoped softDelete must not hit fallback/global toast")

    win1Toast.lastAction?.handler()
    try check(undoCallbackFired, "Undo callback must fire to restore caller window selection")
    try checkEqual(store.sessions.count, 1)
}

// MARK: - Suite 27: Shared Handoff Store & AskDeepSeekRunner Intent Logic

private func testSharedHandoffStoreAndAskDeepSeekRunner() async throws {
    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-handoff-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let store = SharedHandoffStore(baseDirectory: dir)
    let samplePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    let deepLink: URL = try checkNotNil(store.save(
        id: "share-42",
        text: "总结重点",
        url: "https://swift.org/concurrency",
        pageTitle: "Swift Concurrency",
        files: [
            SharedHandoffFileData(filename: "../unsafe/diagram.png", mimeType: "image/png", data: samplePNG, isImage: true)
        ]
    ))
    try checkEqual(DeepLink.parse(deepLink), .share(handoffId: "share-42"))
    try check(store.consume(id: "../escape") == nil, "Path traversal ids must be rejected")

    let consumed = try checkNotNil(store.consume(id: "share-42"))
    try checkEqual(consumed.files.count, 1)
    try checkEqual(consumed.files[0].attachment.filename, "diagram.png")
    try checkEqual(consumed.files[0].data, samplePNG)
    let prompt = SharedHandoffStore.composePrompt(from: consumed.payload)
    try check(
        prompt.contains("Swift Concurrency") && prompt.contains("https://swift.org/concurrency") && prompt.contains("总结重点"),
        "Composed handoff prompt must include title, URL, and text"
    )
    try check(store.consume(id: "share-42") == nil, "Consumed share handoff must be removed cleanly")

    // AskDeepSeekRunner validation & streaming collection
    let missingKeyErr: AskDeepSeekError? = await {
        do {
            _ = try await AskDeepSeekRunner.ask(
                question: "Hi",
                thinking: false,
                config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: ""),
                model: "deepseek-flash",
                customSystemPrompt: "",
                locale: .zhCN,
                location: nil,
                client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } }
            )
            return nil
        } catch let e as AskDeepSeekError {
            return e
        } catch {
            return nil
        }
    }()
    try checkEqual(missingKeyErr, .missingAPIKey)

    final class CapturedRequestBox: @unchecked Sendable {
        var lastBody: CreateMessageRequest?
    }
    let box = CapturedRequestBox()
    let answer = try await AskDeepSeekRunner.ask(
        question: "解释 Swift Actor",
        thinking: true,
        search: false,
        config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: "sk-test"),
        model: "deepseek-reasoner",
        customSystemPrompt: "简洁回答",
        locale: .zhCN,
        location: nil,
        client: MockDeepSeekClient { body in
            box.lastBody = body
            return AsyncThrowingStream { continuation in
                continuation.yield(.messageStart(id: "intent-msg-1", usage: nil))
                continuation.yield(.contentBlockStart(index: 0, block: .thinking("思考", signature: nil)))
                continuation.yield(.contentBlockStop(index: 0))
                continuation.yield(.contentBlockStart(index: 1, block: .text("Actor 串行保护状态。", citations: nil)))
                continuation.yield(.contentBlockStop(index: 1))
                continuation.yield(.messageDelta(stopReason: .endTurn, title: nil, usage: nil))
                continuation.yield(.messageStop)
                continuation.finish()
            }
        }
    )
    try checkEqual(answer, "Actor 串行保护状态。")
    try checkEqual(box.lastBody?.thinking.type, "enabled")
    try checkEqual(box.lastBody?.model, "deepseek-flash", "Retired model ids are mapped before hitting the API")
    try checkEqual(box.lastBody?.outputConfig?.effort, "high")
    try check(box.lastBody?.system.contains("简洁回答") == true, "Request system prompt must include custom system prompt")
}

// MARK: - Suite 28: Per-Window New-Chat Draft Isolation, External Entry Preservation & Foreground Onboarding

@MainActor
private func testPerWindowNewChatDraftsExternalEntriesAndOnboarding() async throws {
    // 1. Independent per-window new-chat draft stacks & ChatStore send isolation
    let winA = NewChatDraftStack(windowDraftId: "win-A")
    let winB = NewChatDraftStack(windowDraftId: "win-B")
    try check(winA.activeKey != winB.activeKey, "Two windows must own distinct new-chat draft keys")

    let dir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-windraft-\(UUID().uuidString)", isDirectory: true)
    let repo = SessionRepository(root: dir)
    defer { try? FileManager.default.removeItem(at: dir) }

    let suite = "deepseek.test.wd.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults, keychain: InMemoryKeychainStore(["chat-demo:api-key": "sk-test"]))

    let drafts = MockDrafts()
    drafts.queued[winA.activeKey] = PreparedDraft(text: "Window A draft", files: [])
    drafts.queued[winB.activeKey] = PreparedDraft(text: "Window B draft", files: [])

    let store = ChatStore(
        client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
        repository: repo,
        settings: settings,
        drafts: drafts,
        uploads: MockUploads(),
        readAloud: MockReadAloud(),
        toast: MockToast(),
        backgroundCoordinator: NoopBackgroundGenerationCoordinator()
    )
    await store.initialize()

    let createdFromA = store.sendReturningSessionId(from: nil, draftKey: winA.activeKey, makeActive: false)
    try check(createdFromA != nil, "Sending window A new-chat draft must create a session")
    try check(drafts.queued[winA.activeKey] == nil, "Sending window A draft must clear window A's slot")
    try checkEqual(drafts.queued[winB.activeKey]?.text, "Window B draft", "Sending window A must NOT clear window B's draft")

    // 2. External entries (DeepLink + Share) never overwrite or concatenate existing unsent text
    var draftTexts: [String: String] = [:]
    var stack = NewChatDraftStack(windowDraftId: "win-main")

    // Empty draft -> fills in place
    let emptySlot = stack.prepareForExternalEntry(currentHasContent: false, makeSlotId: { "unused" })
    try checkEqual(emptySlot, stack.baseKey, "Empty draft must fill in place")

    // User types original text
    draftTexts[stack.activeKey] = "正在写给产品经理的方案"

    // DeepLink arrives -> opens fresh slot, keeps original intact
    let linkSlot = stack.prepareForExternalEntry(
        currentHasContent: !(draftTexts[stack.activeKey] ?? "").isEmpty,
        makeSlotId: { "link-1" }
    )
    draftTexts[linkSlot] = "DeepLink prompt"
    try check(linkSlot != stack.baseKey, "DeepLink must open an independent draft slot when input is non-empty")
    try checkEqual(draftTexts[stack.baseKey], "正在写给产品经理的方案", "Original draft must stay intact")
    try checkEqual(draftTexts[linkSlot], "DeepLink prompt", "External content must not be concatenated with original")

    // Share arrives -> opens another fresh slot, keeping both previous drafts intact
    let shareSlot = stack.prepareForExternalEntry(
        currentHasContent: !(draftTexts[stack.activeKey] ?? "").isEmpty,
        makeSlotId: { "share-1" }
    )
    draftTexts[shareSlot] = "Shared webpage summary"
    try checkEqual(stack.preservedKeys, [stack.baseKey, linkSlot])

    // SceneStorage encode/decode round-trip survives window restoration
    let restoredStack = try checkNotNil(NewChatDraftStack.decoded(from: stack.encoded()))
    try checkEqual(restoredStack, stack, "NewChatDraftStack must round-trip cleanly via SceneStorage")

    // User switches back to original draft (index 0) -> current share draft stays preserved too
    let recoveredOriginal = stack.restorePreservedDraft(
        at: 0,
        currentHasContent: !(draftTexts[stack.activeKey] ?? "").isEmpty,
        hasContent: { !(draftTexts[$0] ?? "").isEmpty }
    )
    try checkEqual(recoveredOriginal, stack.baseKey)
    try checkEqual(draftTexts[stack.activeKey], "正在写给产品经理的方案")
    try check(stack.preservedKeys.contains(shareSlot), "Switching back must not lose the external share draft")

    // Sending active draft promotes latest preserved draft back automatically
    draftTexts.removeValue(forKey: stack.activeKey)
    stack.handleActiveDraftSent { !(draftTexts[$0] ?? "").isEmpty }
    try checkEqual(stack.activeKey, shareSlot, "After sending, latest preserved draft should become active")

    // 3. OnboardingPresentationPolicy picks active foreground window (NOT hardcoded window #1) once app-wide
    let w1 = UUID()
    let w2 = UUID()
    let now = Date()
    let snapshots = [
        WindowSnapshot(windowId: w1, activeSessionId: nil, isActive: false, lastFocusedAt: now.addingTimeInterval(-20)),
        WindowSnapshot(windowId: w2, activeSessionId: nil, isActive: true, lastFocusedAt: now)
    ]
    var onboarding = OnboardingPresentationPolicy()
    try check(
        !onboarding.claimWindowIfNeeded(candidateId: w1, windows: snapshots, hasAPIKey: false, hasSeenOnboarding: false),
        "Inactive window #1 must NOT steal onboarding from the active foreground window"
    )
    try check(
        onboarding.claimWindowIfNeeded(candidateId: w2, windows: snapshots, hasAPIKey: false, hasSeenOnboarding: false),
        "Active foreground window #2 must claim onboarding"
    )
    try check(
        !onboarding.claimWindowIfNeeded(candidateId: w1, windows: snapshots, hasAPIKey: false, hasSeenOnboarding: false),
        "Onboarding must never present a second time across the app"
    )
}

// MARK: - Suite 29: Share Handoff Partial Import, Transparent PNG Preservation & Crash Recovery

private func makeTestImageFile(at url: URL, uti: CFString, withAlpha: Bool) throws {
    let width = 8
    let height = 8
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = withAlpha
        ? CGImageAlphaInfo.premultipliedLast.rawValue
        : CGImageAlphaInfo.noneSkipLast.rawValue
    guard let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: bitmapInfo
    ) else {
        throw TestFailure(description: "Failed to create CGContext")
    }
    if withAlpha {
        ctx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.3, green: 0.42, blue: 1.0, alpha: 0.5)
        ctx.fill(CGRect(x: 2, y: 2, width: 4, height: 4))
    } else {
        ctx.setFillColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    guard let cgImage = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
        throw TestFailure(description: "Failed to create CGImageDestination")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw TestFailure(description: "Failed to finalize test image at \(url.path)")
    }
}

private func testShareHandoffPartialImportTransparentPNGAndCrashRecovery() throws {
    let rootDir = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("deepseek-test-share-hard-\(UUID().uuidString)", isDirectory: true)
    let sourceDir = rootDir.appendingPathComponent("sources", isDirectory: true)
    let stageDir = rootDir.appendingPathComponent("stage", isDirectory: true)
    let appGroupDir = rootDir.appendingPathComponent("appgroup", isDirectory: true)
    let draftsDir = rootDir.appendingPathComponent("drafts", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: rootDir) }

    try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

    // 1. Build 10 opaque JPEGs + 1 transparent PNG + 1 transparent TIFF (non-web alpha image)
    var stagedFiles: [SharedHandoffStagedFile] = []
    for i in 1...10 {
        let jpgURL = sourceDir.appendingPathComponent("photo_\(i).jpg")
        try makeTestImageFile(at: jpgURL, uti: UTType.jpeg.identifier as CFString, withAlpha: false)
        let norm = try checkNotNil(SharedImageNormalizer.normalizeFile(
            at: jpgURL,
            suggestedName: "photo_\(i).jpg",
            fallbackIndex: i - 1,
            destinationDirectory: stageDir
        ))
        try check(norm.copiedOriginal, "Web-native JPEG should be copied without re-decoding")
        try checkEqual(norm.mimeType, "image/jpeg")
        stagedFiles.append(SharedHandoffStagedFile(
            filename: norm.filename,
            mimeType: norm.mimeType,
            sourceURL: norm.fileURL,
            byteSize: norm.byteSize,
            isImage: true
        ))
    }

    let pngURL = sourceDir.appendingPathComponent("sticker_alpha.png")
    try makeTestImageFile(at: pngURL, uti: UTType.png.identifier as CFString, withAlpha: true)
    let originalPNGBytes = try Data(contentsOf: pngURL)
    let pngNorm = try checkNotNil(SharedImageNormalizer.normalizeFile(
        at: pngURL,
        suggestedName: "sticker_alpha.png",
        fallbackIndex: 10,
        destinationDirectory: stageDir
    ))
    try check(pngNorm.copiedOriginal, "PNG must be copied untouched without JPEG conversion")
    try checkEqual(pngNorm.mimeType, "image/png")
    try check(pngNorm.filename.hasSuffix(".png"), "Transparent PNG filename must stay .png")
    try check(pngNorm.hasAlpha, "Transparent PNG must report hasAlpha == true")
    try check(SharedImageNormalizer.imageHasAlpha(at: pngNorm.fileURL), "Staged PNG must preserve alpha transparency")
    try checkEqual(try Data(contentsOf: pngNorm.fileURL), originalPNGBytes, "PNG bytes must be identical")
    stagedFiles.append(SharedHandoffStagedFile(
        filename: pngNorm.filename,
        mimeType: pngNorm.mimeType,
        sourceURL: pngNorm.fileURL,
        byteSize: pngNorm.byteSize,
        isImage: true
    ))

    // Also verify a non-web image WITH alpha (TIFF) transcodes to PNG instead of JPEG
    let tiffURL = sourceDir.appendingPathComponent("layer.tiff")
    try makeTestImageFile(at: tiffURL, uti: UTType.tiff.identifier as CFString, withAlpha: true)
    let tiffNorm = try checkNotNil(SharedImageNormalizer.normalizeFile(
        at: tiffURL,
        suggestedName: "layer.tiff",
        fallbackIndex: 11,
        destinationDirectory: stageDir
    ))
    try checkEqual(tiffNorm.mimeType, "image/png", "Transparent TIFF must transcode to PNG, never JPEG")
    try check(SharedImageNormalizer.imageHasAlpha(at: tiffNorm.fileURL), "Transcoded transparent image must keep alpha")

    // 2. Partition 10 images + 1 oversized file (65 MB PDF) + 1 transparent PNG -> keeps 11 valid, explains oversized
    struct CandidateItem {
        let name: String
        let byteCount: Int64
        let isImage: Bool
    }
    var mixedBatch = stagedFiles.map { CandidateItem(name: $0.filename, byteCount: $0.byteSize, isImage: true) }
    mixedBatch.insert(CandidateItem(name: "huge_report.pdf", byteCount: 65 * 1024 * 1024, isImage: false), at: 5)

    let partitioned = SharedAttachmentPolicy.partition(
        mixedBatch,
        existingCount: 0,
        name: \.name,
        byteCount: \.byteCount,
        isImage: \.isImage
    )
    try checkEqual(partitioned.accepted.count, 11, "All 10 JPEGs + 1 transparent PNG must be accepted")
    try checkEqual(partitioned.rejected.count, 1, "Only oversized PDF should be rejected")
    try checkEqual(partitioned.rejected[0].filename, "huge_report.pdf")
    try checkEqual(partitioned.rejected[0].reason, .tooLarge(maxMB: 64))
    let noticeZH = SharedAttachmentPolicy.formatSkippedSummary(
        importedCount: partitioned.accepted.count,
        skipped: partitioned.rejected,
        isChinese: true
    )
    try check(
        noticeZH.contains("11") && noticeZH.contains("huge_report.pdf") && noticeZH.contains("64 MB"),
        "Skipped summary must clearly explain imported count and skipped filename/reason"
    )

    // 3. Two-phase handoff & mid-import kill recovery (load without deleting -> restart still finds package!)
    let handoffStore = SharedHandoffStore(baseDirectory: appGroupDir)
    let savedURL = try checkNotNil(handoffStore.saveStagedFiles(
        id: "share-batch-1",
        text: "帮我整理这 11 张图",
        stagedFiles: stagedFiles,
        skippedAttachments: partitioned.rejected
    ))
    try checkEqual(DeepLink.parse(savedURL), .share(handoffId: "share-batch-1"))
    try checkEqual(handoffStore.pendingIDs(), ["share-batch-1"])

    // Simulate host app starting import, reading package, and being killed BEFORE acknowledge()
    let preCrashLoad = try checkNotNil(handoffStore.load(id: "share-batch-1"))
    try checkEqual(preCrashLoad.files.count, 11)
    try checkEqual(handoffStore.pendingIDs(), ["share-batch-1"], "Package must stay on disk until acknowledged")

    // Simulate relaunch: pendingIDs() automatically recovers the unimported share
    let relaunchLoad = try checkNotNil(handoffStore.loadData(id: "share-batch-1"))
    try checkEqual(relaunchLoad.files.count, 11)
    try checkEqual(relaunchLoad.payload.skippedAttachments, partitioned.rejected)
    let recoveredPNG = try checkNotNil(relaunchLoad.files.first(where: { $0.attachment.filename == "sticker_alpha.png" }))
    try checkEqual(recoveredPNG.data, originalPNGBytes, "Recovered PNG data must preserve transparency bytes")

    // Durable DraftPersistence round-trip for text + attachments before acknowledge()
    let draftPersistence = DraftPersistence(fileURL: draftsDir.appendingPathComponent("drafts.json"))
    let draftKey = "new:win-recovery"
    try check(draftPersistence.save([draftKey: "帮我整理这 11 张图"]), "Draft text persistence must succeed")
    var persistedMetas: [PersistedDraftAttachment] = []
    for (idx, file) in relaunchLoad.files.enumerated() {
        let attId = "att-\(idx)"
        try check(draftPersistence.saveAttachmentData(file.data, id: attId), "Attachment binary persistence must succeed")
        persistedMetas.append(PersistedDraftAttachment(
            id: attId,
            name: file.attachment.filename,
            mimeType: file.attachment.mimeType,
            isImage: file.attachment.isImage
        ))
    }
    try check(draftPersistence.saveAttachments([draftKey: persistedMetas]), "Draft attachments metadata persistence must succeed")

    // Only now acknowledge -> shared package deleted, durable draft intact across next relaunch!
    handoffStore.acknowledge(id: "share-batch-1")
    try check(handoffStore.pendingIDs().isEmpty, "Acknowledged package must be deleted cleanly")

    let freshPersistence = DraftPersistence(fileURL: draftsDir.appendingPathComponent("drafts.json"))
    try checkEqual(freshPersistence.load()[draftKey], "帮我整理这 11 张图")
    let restoredMetas = freshPersistence.loadAttachments()[draftKey] ?? []
    try checkEqual(restoredMetas.count, 11, "All 11 draft attachments must survive app restart")
    let pngMeta = try checkNotNil(restoredMetas.first(where: { $0.name == "sticker_alpha.png" }))
    try checkEqual(freshPersistence.loadAttachmentData(id: pngMeta.id), originalPNGBytes)
}

// MARK: - Suite 30: Shortcuts DeepThink Timeout & Cold-Start Single-Window Notification Routing

private func testShortcutsTimeoutAndColdStartNotificationRouting() async throws {
    // 1. Hanging DeepThink request hits timeoutSeconds -> .timedOut(thinking: true)
    let deepThinkTimeoutErr: AskDeepSeekError? = await {
        do {
            _ = try await AskDeepSeekRunner.ask(
                question: "复杂数学证明",
                thinking: true,
                config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: "sk-test"),
                model: "deepseek-reasoner",
                customSystemPrompt: "",
                locale: .zhCN,
                location: nil,
                client: MockDeepSeekClient { _ in
                    AsyncThrowingStream { _ in
                        // Intentionally never finishes to simulate long DeepThink exceeding Shortcuts budget.
                    }
                },
                timeoutSeconds: 0.05
            )
            return nil
        } catch let e as AskDeepSeekError {
            return e
        } catch {
            return nil
        }
    }()
    try checkEqual(deepThinkTimeoutErr, .timedOut(thinking: true), "DeepThink timeout must report thinking=true")

    // 2. Non-thinking request timeout -> .timedOut(thinking: false)
    let standardTimeoutErr: AskDeepSeekError? = await {
        do {
            _ = try await AskDeepSeekRunner.ask(
                question: "快速问答",
                thinking: false,
                config: APIConfig(baseURL: APIConfig.defaultBaseURL, apiKey: "sk-test"),
                model: "deepseek-v4-pro",
                customSystemPrompt: "",
                locale: .zhCN,
                location: nil,
                client: MockDeepSeekClient { _ in
                    AsyncThrowingStream { continuation in
                        continuation.finish(throwing: URLError(.timedOut))
                    }
                }
            )
            return nil
        } catch let e as AskDeepSeekError {
            return e
        } catch {
            return nil
        }
    }()
    try checkEqual(standardTimeoutErr, .timedOut(thinking: false), "URLError.timedOut must map cleanly")

    // 3. Cold-start notification tap: 0 windows -> nil (queues pending launch request for single opening window);
    //    when single window boots -> routes exclusively to that window, never opening a duplicate window.
    try check(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "notif-s1", among: []) == nil,
        "Cold-start notification before any window exists must queue pending launch request"
    )
    let singleWin = UUID()
    let coldBootSnapshots = [
        WindowSnapshot(windowId: singleWin, activeSessionId: nil, isActive: true, lastFocusedAt: Date())
    ]
    try checkEqual(
        WindowRoutingPolicy.targetWindowId(forNotificationSession: "notif-s1", among: coldBootSnapshots),
        singleWin,
        "Notification must open target session inside the single active window"
    )
}

// MARK: - Final Pre-Release Security & Search Snippet Suites

private final class MockRecordingURLProtocol: URLProtocol, @unchecked Sendable {
    enum StubResult {
        case data(statusCode: Int, data: Data)
        case chunkedData(statusCode: Int, chunks: [Data])
        case headerOnly(statusCode: Int, contentLength: Int64)
        case redirect(statusCode: Int, location: URL)
    }

    private static let lock = NSLock()
    private static var _recordedURLs: [URL] = []
    private static var _chunksDelivered = 0
    private static var _handler: (@Sendable (URLRequest) -> StubResult)?

    private let stateLock = NSLock()
    private var _stopped = false

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _stopped
    }

    static func reset(handler: (@Sendable (URLRequest) -> StubResult)? = nil) {
        lock.lock()
        _recordedURLs.removeAll()
        _chunksDelivered = 0
        _handler = handler
        lock.unlock()
    }

    static var recordedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return _recordedURLs
    }

    static var chunksDelivered: Int {
        lock.lock()
        defer { lock.unlock() }
        return _chunksDelivered
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        Self.lock.lock()
        Self._recordedURLs.append(url)
        let handler = Self._handler
        Self.lock.unlock()

        let result = handler?(request) ?? .data(statusCode: 200, data: Data([0x89, 0x50, 0x4E, 0x47]))
        switch result {
        case let .data(statusCode, data):
            if let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)

        case let .headerOnly(statusCode, contentLength):
            let response = URLResponse(
                url: url,
                mimeType: "image/png",
                expectedContentLength: Int(contentLength),
                textEncodingName: nil
            )
            if statusCode == 200 {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            } else if let http = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(contentLength)]
            ) {
                client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            }
            if !isStopped {
                client?.urlProtocolDidFinishLoading(self)
            }

        case let .chunkedData(statusCode, chunks):
            if let response = HTTPURLResponse(url: url, statusCode: statusCode, httpVersion: "HTTP/1.1", headerFields: nil) {
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else { return }
                for chunk in chunks {
                    Thread.sleep(forTimeInterval: 0.01)
                    if self.isStopped { return }
                    Self.lock.lock()
                    Self._chunksDelivered += 1
                    Self.lock.unlock()
                    self.client?.urlProtocol(self, didLoad: chunk)
                }
                if !self.isStopped {
                    self.client?.urlProtocolDidFinishLoading(self)
                }
            }

        case let .redirect(statusCode, location):
            if let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": location.absoluteString]
            ) {
                let redirected = URLRequest(url: location)
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
                // If redirect is declined by the task delegate, delivering the 3xx response + finishing completes cleanly without following.
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            }
        }
    }

    override func stopLoading() {
        stateLock.lock()
        _stopped = true
        stateLock.unlock()
    }
}

private func makeInterceptedSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockRecordingURLProtocol.self]
    config.timeoutIntervalForRequest = 5
    return URLSession(configuration: config)
}

@MainActor
private func testRemoteMarkdownImagePolicyLoaderAndPDFExport() async throws {
    // 1. Policy enforces HTTPS-only with non-empty host.
    try check(RemoteImagePolicy.validatedHTTPSURL("https://cdn.example.com/a.png") != nil, "HTTPS URL should be valid")
    try check(RemoteImagePolicy.validatedHTTPSURL("http://insecure.example.com/a.png") == nil, "HTTP URL must be rejected")
    try check(RemoteImagePolicy.validatedHTTPSURL("file:///tmp/a.png") == nil, "file URL must be rejected")
    try check(RemoteImagePolicy.validatedHTTPSURL("data:image/png;base64,AAAA") == nil, "data URL must be rejected")
    try checkEqual(RemoteImagePolicy.displayHost(for: "https://Assets.Example.com/img.png"), "assets.example.com")

    // 2. Parsing Markdown containing remote images (streaming & finished) issues ZERO outgoing requests.
    MockRecordingURLProtocol.reset { _ in
        .data(statusCode: 200, data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]))
    }
    let loader = RemoteImageLoader(session: makeInterceptedSession())

    let sampleMD = """
    ![Architecture](https://cdn.example.com/arch.png)

    ![Second Diagram](https://cdn.example.com/second.png)

    ![Legacy HTTP](http://legacy.example.com/old.png)
    """
    let engine = IncrementalMarkdownEngine()
    _ = engine.parse(String(sampleMD.prefix(40)), isStreaming: true)
    let blocks = engine.parse(sampleMD, isStreaming: false)
    let parsedInlines = blocks.flatMap { block -> [MarkdownInline] in
        if case let .paragraph(raw) = block { return MarkdownInlineParser.parse(raw) }
        return []
    }
    try check(parsedInlines.contains(where: { $0.containsImage }), "Markdown AST should retain parsed image nodes")
    try checkEqual(MockRecordingURLProtocol.recordedURLs.count, 0, "Parsing Markdown images must emit zero network requests")
    try checkEqual(loader.debugRequestCount, 0, "RemoteImageLoader must record zero requests without tap")

    // 3. HTTP image load attempt triggers ZERO network requests and returns blockedNonHTTPS.
    let httpResult = await loader.load(urlString: "http://legacy.example.com/old.png")
    try checkEqual(httpResult, .blockedNonHTTPS)
    try checkEqual(MockRecordingURLProtocol.recordedURLs.count, 0, "HTTP image must not trigger any network request")
    try checkEqual(loader.debugRequestCount, 0)

    // 4. Tapping ONE HTTPS image loads ONLY that single URL; unclicked images stay unrequested.
    let tapResult = await loader.load(urlString: "https://cdn.example.com/arch.png")
    guard case let .loaded(bytes) = tapResult else {
        throw TestFailure(description: "Expected tapped HTTPS image to load, got \(tapResult)")
    }
    try check(!bytes.isEmpty, "Tapped HTTPS image should return non-empty image bytes")
    try checkEqual(MockRecordingURLProtocol.recordedURLs.map(\.absoluteString), ["https://cdn.example.com/arch.png"])
    try checkEqual(loader.debugRequestCount, 1)

    // 5. HTTPS -> HTTP redirect is blocked cleanly without contacting the HTTP redirect destination.
    MockRecordingURLProtocol.reset { req in
        if req.url?.host == "cdn.example.com" {
            return .redirect(statusCode: 302, location: URL(string: "http://downgrade.example.com/pixel.png")!)
        }
        return .data(statusCode: 200, data: Data([1, 2, 3, 4]))
    }
    let downgradeResult = await loader.load(urlString: "https://cdn.example.com/redirect-http.png")
    try checkEqual(downgradeResult, .blockedNonHTTPS, "HTTPS -> HTTP redirect must be blocked cleanly")
    try check(!MockRecordingURLProtocol.recordedURLs.contains { $0.host == "downgrade.example.com" },
              "Blocked HTTP redirect destination must never be requested")

    // 5b. Cross-host HTTPS redirect does NOT auto-follow; returns targetHost and requires a second explicit tap.
    MockRecordingURLProtocol.reset { req in
        if req.url?.host == "cdn.example.com" {
            return .redirect(statusCode: 302, location: URL(string: "https://mirror.example.org/final.png")!)
        }
        return .data(statusCode: 200, data: Data([5, 6, 7, 8]))
    }
    let crossRedirectResult = await loader.load(urlString: "https://cdn.example.com/redirect-other.png")
    try checkEqual(
        crossRedirectResult,
        .redirected(targetURL: URL(string: "https://mirror.example.org/final.png")!, targetHost: "mirror.example.org"),
        "Cross-host redirect must pause and report target host instead of auto-following"
    )
    try check(!MockRecordingURLProtocol.recordedURLs.contains { $0.host == "mirror.example.org" },
              "Cross-host redirect target must NOT be contacted automatically")

    // Second explicit tap loads directly from mirror.example.org only.
    MockRecordingURLProtocol.reset { _ in
        .data(statusCode: 200, data: Data([5, 6, 7, 8]))
    }
    let confirmedResult = await loader.load(urlString: "https://mirror.example.org/final.png")
    try checkEqual(confirmedResult, .loaded(Data([5, 6, 7, 8])))
    try checkEqual(MockRecordingURLProtocol.recordedURLs.map(\.host), ["mirror.example.org"])

    // 5c. Streaming byte cap aborts immediately on header Content-Length > maxBytes AND mid-stream chunk overflow.
    let smallLoader = RemoteImageLoader(session: makeInterceptedSession(), maxBytes: 1024)
    MockRecordingURLProtocol.reset { _ in
        .headerOnly(statusCode: 200, contentLength: 2048)
    }
    let headerTooLarge = await smallLoader.load(urlString: "https://cdn.example.com/huge-header.png")
    try checkEqual(headerTooLarge, .tooLarge)

    MockRecordingURLProtocol.reset { _ in
        .chunkedData(statusCode: 200, chunks: [
            Data(repeating: 1, count: 600),
            Data(repeating: 2, count: 600),
            Data(repeating: 3, count: 600),
            Data(repeating: 4, count: 600)
        ])
    }
    let streamTooLarge = await smallLoader.load(urlString: "https://cdn.example.com/huge-stream.png")
    try checkEqual(streamTooLarge, .tooLarge, "Streaming upload over maxBytes must stop immediately with .tooLarge")
    try check(MockRecordingURLProtocol.chunksDelivered <= 3,
              "Streaming cap must abort before reading trailing chunks, delivered=\(MockRecordingURLProtocol.chunksDelivered)")

    // 5d. Off-main-thread downsampling scales oversized images down to requested maxPixelSize.
    let largeColorSpace = CGColorSpaceCreateDeviceRGB()
    guard let bitmap = CGContext(
        data: nil,
        width: 1600,
        height: 1000,
        bitsPerComponent: 8,
        bytesPerRow: 1600 * 4,
        space: largeColorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ), let largeCG = bitmap.makeImage() else {
        throw TestFailure(description: "Failed to build test bitmap")
    }
    let pngData = NSMutableData()
    guard let imgDest = CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil) else {
        throw TestFailure(description: "Failed to create PNG image destination")
    }
    CGImageDestinationAddImage(imgDest, largeCG, nil)
    CGImageDestinationFinalize(imgDest)

    let downsampled = await Task.detached {
        RemoteImageDecoder.downsampleCGImage(data: pngData as Data, maxPixelSize: 480)
    }.value
    let decodedCG: CGImage = try checkNotNil(downsampled, "Downsampler must decode valid PNG off main thread")
    try check(max(decodedCG.width, decodedCG.height) <= 480,
              "Downsampled dimensions must stay within 480px, got \(decodedCG.width)x\(decodedCG.height)")

    // 6. PDF editorial HTML export never emits <img> tags or remote image URLs (Markdown images OR raw HTML <img>).
    var u = makeUser(id: "pdf-img-u", content: "Export check")
    u.selectedChildId = "pdf-img-a"
    let a = makeAssistant(
        id: "pdf-img-a",
        text: "See ![Secret chart](https://tracker.example.com/pixel.png) and raw <img src=\"https://tracker.example.com/raw.png\">.",
        parentId: "pdf-img-u"
    )
    let session = Session(id: "pdf-img-s", title: "PDF Safety", createdAt: Date(), updatedAt: Date(),
                          messages: [.user(u), .assistant(a)], rootMessageId: "pdf-img-u")
    let html: String = try checkNotNil(ConversationExportBuilder.editorialHTML(for: session, locale: .enUS))
    try check(html.contains("Secret chart"), "PDF export should preserve alt description")
    try check(!html.lowercased().contains("<img"), "PDF editorial HTML must never emit unescaped <img> tags")
    try check(!html.contains("https://tracker.example.com/pixel.png"),
              "PDF editorial HTML must not embed Markdown image URLs")
    try check(html.contains("&lt;img src=&quot;https://tracker.example.com/raw.png&quot;&gt;"),
              "Raw HTML <img> must stay escaped in PDF editorial HTML")
}

private func testSameHostFaviconPolicyAndRedirectBlocking() async throws {
    // 1. Same-host siteIcon is preserved.
    let sameHost = Source(
        url: "https://docs.example.com/swift/actors",
        title: "Docs",
        siteName: "docs.example.com",
        siteIcon: "https://docs.example.com/assets/favicon-32.png",
        index: 1
    )
    let resolvedSame: FaviconPolicy.Resolution = try checkNotNil(FaviconPolicy.resolve(for: sameHost))
    try checkEqual(resolvedSame.url.absoluteString, "https://docs.example.com/assets/favicon-32.png")
    try checkEqual(resolvedSame.expectedHost, "docs.example.com")

    // 2. Cross-host siteIcon is ignored and falls back to <sourceHost>/favicon.ico.
    let crossHost = Source(
        url: "https://docs.example.com/guide",
        title: "Guide",
        siteName: "docs.example.com",
        siteIcon: "https://cdn.thirdparty.net/tracker.png",
        index: 2
    )
    let resolvedCross: FaviconPolicy.Resolution = try checkNotNil(FaviconPolicy.resolve(for: crossHost))
    try checkEqual(resolvedCross.url.absoluteString, "https://docs.example.com/favicon.ico")
    try checkEqual(resolvedCross.expectedHost, "docs.example.com")

    // 3. HTTPS source page rejects insecure http:// same-host siteIcon and uses https://<host>/favicon.ico.
    let downgradeIcon = Source(
        url: "https://docs.example.com/guide",
        title: "Guide",
        siteName: "docs.example.com",
        siteIcon: "http://docs.example.com/favicon.png",
        index: 3
    )
    let resolvedDowngrade: FaviconPolicy.Resolution = try checkNotNil(FaviconPolicy.resolve(for: downgradeIcon))
    try checkEqual(resolvedDowngrade.url.absoluteString, "https://docs.example.com/favicon.ico")

    // 4. Cross-host 302 redirect is NOT followed via SameHostRedirectDelegate.
    MockRecordingURLProtocol.reset { req in
        if req.url?.host == "docs.example.com" && req.url?.path == "/favicon.ico" {
            return .redirect(statusCode: 302, location: URL(string: "https://evil-tracker.org/pixel.png")!)
        }
        return .data(statusCode: 200, data: Data([9, 8, 7]))
    }
    let session = makeInterceptedSession()
    let delegateCross = SameHostRedirectDelegate(expectedHost: "docs.example.com", allowHTTP: false)
    let (_, crossResponse) = try await session.data(
        for: URLRequest(url: resolvedCross.url),
        delegate: delegateCross
    )
    let crossHTTP = crossResponse as? HTTPURLResponse
    try checkEqual(crossHTTP?.statusCode, 302, "Blocked cross-host redirect must surface 3xx failure")
    try check(!MockRecordingURLProtocol.recordedURLs.contains { $0.host == "evil-tracker.org" },
              "Cross-host redirect destination must never be requested")

    // 5. Same-host 302 redirect IS allowed by SameHostRedirectDelegate.
    MockRecordingURLProtocol.reset { req in
        if req.url?.host == "docs.example.com" && req.url?.path == "/favicon.ico" {
            return .redirect(statusCode: 302, location: URL(string: "https://docs.example.com/static/icon.png")!)
        }
        return .data(statusCode: 200, data: Data([1, 2, 3]))
    }
    let (_, sameResponse) = try await session.data(
        for: URLRequest(url: URL(string: "https://docs.example.com/favicon.ico")!),
        delegate: delegateCross
    )
    try checkEqual((sameResponse as? HTTPURLResponse)?.statusCode, 200)
    try check(MockRecordingURLProtocol.recordedURLs.contains { $0.absoluteString == "https://docs.example.com/static/icon.png" },
              "Same-host redirect should be followed")

    // 6. Favicon session configuration is ephemeral with cookies and credential storage disabled.
    let faviconConfig = FaviconPolicy.makeSessionConfiguration()
    try check(!faviconConfig.isPersistentCookieEnabledCompat, "Helper sanity check")
    try checkEqual(faviconConfig.httpShouldSetCookies, false)
    try checkEqual(faviconConfig.httpCookieAcceptPolicy, .never)
    try check(faviconConfig.httpCookieStorage == nil, "Ephemeral favicon session must not store cookies")
    try check(faviconConfig.urlCredentialStorage == nil, "Ephemeral favicon session must not persist credentials")
}

private extension URLSessionConfiguration {
    var isPersistentCookieEnabledCompat: Bool {
        httpCookieStorage != nil && httpShouldSetCookies
    }
}

private func testWebRenderCSPPolicy() throws {
    for (name, csp) in [("Mermaid", WebRenderSecurity.mermaidCSP), ("KaTeX", WebRenderSecurity.katexCSP)] {
        try check(csp.contains("default-src 'none'"), "\(name) CSP must deny by default")
        try check(csp.contains("img-src data: blob:"), "\(name) CSP must allow only data:/blob: images")
        try check(csp.contains("font-src 'self' data:"), "\(name) CSP must restrict fonts to self/data")
        try check(csp.contains("connect-src 'none'") && csp.contains("frame-src 'none'"),
                  "\(name) CSP must block network connects and subframes")
        try check(!csp.contains("http:") && !csp.contains("https:") && !csp.contains("*"),
                  "\(name) CSP must never whitelist http/https or wildcards")
    }
    try check(WebRenderSecurity.mermaidCSP.contains("style-src 'unsafe-inline'"), "Mermaid CSP style rule mismatch")
    try check(WebRenderSecurity.katexCSP.contains("style-src 'self' 'unsafe-inline'"), "KaTeX CSP style rule mismatch")

    try check(WebRenderSecurity.isAllowedBundleAsset("mermaid.min.js"), "mermaid.min.js should be allowlisted")
    try check(WebRenderSecurity.isAllowedBundleAsset("katex.min.js"), "katex.min.js should be allowlisted")
    try check(WebRenderSecurity.isAllowedBundleAsset("katex.min.css"), "katex.min.css should be allowlisted")
    try check(WebRenderSecurity.isAllowedBundleAsset("KaTeX_Main-Regular.woff2"), "KaTeX woff2 fonts should be allowlisted")
    try check(!WebRenderSecurity.isAllowedBundleAsset("../Info.plist"), "Path traversal must be rejected")
    try check(!WebRenderSecurity.isAllowedBundleAsset("KaTeX_Main-Regular.woff"), "Non-woff2 font must be rejected")
    try check(!WebRenderSecurity.isAllowedBundleAsset("arbitrary.html"), "Arbitrary filenames must be rejected")
}

private func testSearchSnippetsStripMarkdownAndChineseSummarySpacing() throws {
    // 1. Paragraphs, headings, lists, and table cells use · (ZH) / ' · ' (EN) separators.
    let zhMarkdown = """
    **小贴士**
    - 尽量早于 8:30 到西湖边，光线柔和且游人较少。
    - 跨片区优先乘地铁或骑单车，周末景区打车容易堵车。
    """
    let cleanedZh = Session.stripMarkdownForPreview(zhMarkdown)
    try check(!cleanedZh.contains("**") && !cleanedZh.contains("- "), "Markdown tokens must be stripped: \(cleanedZh)")
    try checkEqual(cleanedZh, "小贴士·尽量早于 8:30 到西湖边，光线柔和且游人较少。·跨片区优先乘地铁或骑单车，周末景区打车容易堵车。")

    let mixedMarkdown = "## 结论\n参考 **公式** `Actor` [citation:1] 与 [链接](https://deepseek.com)。"
    let cleanedMixed = Session.stripMarkdownForPreview(mixedMarkdown)
    try checkEqual(cleanedMixed, "结论·参考公式 Actor 与链接。")

    let tableMarkdown = """
    | 时段 | 区域 | 推荐安排 |
    | :--- | ---: | :--- |
    | 周六上午 | 北山街 | 早茶 |
    """
    let cleanedTable = Session.stripMarkdownForPreview(tableMarkdown)
    try checkEqual(cleanedTable, "时段·区域·推荐安排·周六上午·北山街·早茶")

    let enMarkdown = """
    Focus on two walkable neighborhoods.

    | Window | Area | Plan |
    | :--- | :--- | :--- |
    | Sat AM | Higashiyama | Early walk |
    """
    try checkEqual(
        Session.stripMarkdownForPreview(enMarkdown),
        "Focus on two walkable neighborhoods. · Window · Area · Plan · Sat AM · Higashiyama · Early walk"
    )

    // 2. Search snippet uses cleaned text and snaps English truncation to word boundaries.
    let snippetZh = SessionSearchIndex.makeSnippet(from: zhMarkdown, terms: ["地铁"])
    try check(!snippetZh.contains("**") && !snippetZh.contains("- "), "Search snippet must contain no Markdown markers: '\(snippetZh)'")
    try check(snippetZh.contains("·"), "Chinese search snippet should keep middle-dot separators: '\(snippetZh)'")
    let matchZh = snippetZh.range(of: "地铁", options: [.caseInsensitive, .diacriticInsensitive])
    try check(matchZh != nil, "Highlight term must be locatable inside cleaned Chinese snippet: '\(snippetZh)'")

    let wordBoundaryInput = "Air molecules scatter shorter blue wavelengths far more strongly than red Rayleigh scattering phenomena. At sunset, sunlight travels much further through air."
    let boundarySnippet = SessionSearchIndex.makeSnippet(from: wordBoundaryInput, terms: ["light"])
    try check(!boundarySnippet.hasPrefix("…ering") && !boundarySnippet.hasPrefix("…hena"),
              "English snippet must not slice words at the start: '\(boundarySnippet)'")
    try check(!boundarySnippet.hasSuffix("furth…"),
              "English snippet must not slice words at the end: '\(boundarySnippet)'")
    try check(boundarySnippet.range(of: "light", options: [.caseInsensitive, .diacriticInsensitive]) != nil,
              "Snippet must still contain searched term 'light': '\(boundarySnippet)'")

    let longPreview = Session.truncateOnWordBoundary(wordBoundaryInput, maxLength: 55)
    try checkEqual(longPreview, "Air molecules scatter shorter blue wavelengths far…",
                   "Preview truncation must break cleanly on English word boundaries")

    // 3. Searching '$5', '__init__', code snippets, and stripped raw tokens highlights accurately.
    let priceMD = "The pass costs **$5** on weekdays and **$10** on weekends."
    let priceSnippet = SessionSearchIndex.makeSnippet(from: priceMD, terms: ["$5"])
    try check(priceSnippet.range(of: "$5", options: [.caseInsensitive, .diacriticInsensitive]) != nil,
              "Searching '$5' must preserve and highlight '$5': '\(priceSnippet)'")

    let dunderCodeMD = """
    Initialize the class first:

    ```python
    class Limiter:
        def __init__(self, limit):
            hits.removeAll { now - $0 >= window }
    ```
    """
    let initSnippet = SessionSearchIndex.makeSnippet(from: dunderCodeMD, terms: ["__init__"])
    try check(initSnippet.range(of: "__init__", options: [.caseInsensitive, .diacriticInsensitive]) != nil,
              "Searching '__init__' must preserve and highlight '__init__': '\(initSnippet)'")

    let bareDunderProseMD = "Python calls def __init__(self) when constructing a class instance."
    let bareInitSnippet = SessionSearchIndex.makeSnippet(from: bareDunderProseMD, terms: ["__init__"])
    try check(bareInitSnippet.range(of: "__init__", options: [.caseInsensitive, .diacriticInsensitive]) != nil,
              "If cleaning alters '__init__', snippet must fall back to raw text so highlight succeeds: '\(bareInitSnippet)'")

    let codeSnippetQuery = SessionSearchIndex.makeSnippet(from: dunderCodeMD, terms: ["hits.removeAll"])
    try check(codeSnippetQuery.range(of: "hits.removeAll", options: [.caseInsensitive, .diacriticInsensitive]) != nil,
              "Searching a code fragment must preserve and highlight the fragment: '\(codeSnippetQuery)'")
}

// MARK: - Suite 35: MessageUsage output_tokens_details.safety_tokens Decoding

private func testModelLineupAndThinkingEffortEncoding() throws {
    // Only documented Messages API ids are offered; retired ids map to Flash, custom ids pass through.
    try checkEqual(ChatModel.presets, ["deepseek-flash", "deepseek-v4-pro"])
    for legacy in ["deepseek-chat", "deepseek-reasoner", "deepseek-v4-flash", " deepseek-v4-flash-vision-exp "] {
        try checkEqual(ChatModel.canonical(legacy), "deepseek-flash", "\(legacy) must map to deepseek-flash")
    }
    try checkEqual(ChatModel.canonical(""), ChatModel.default)
    try checkEqual(ChatModel.canonical("my-proxy-model"), "my-proxy-model")
    try check(ChatModel.supportsImages("deepseek-flash"), "Flash accepts images")
    try check(!ChatModel.supportsImages("deepseek-v4-pro"), "V4 Pro is text only")

    func json(_ body: CreateMessageRequest) throws -> [String: Any] {
        let data = try JSONEncoder().encode(body)
        return try checkNotNil(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
    let on = try json(CreateMessageRequest(model: "deepseek-reasoner", system: "", messages: [], thinking: true,
                                           effort: .max, tools: [], title: nil))
    try checkEqual(on["model"] as? String, "deepseek-flash")
    try checkEqual((on["thinking"] as? [String: Any])?["type"] as? String, "enabled")
    try checkEqual((on["output_config"] as? [String: Any])?["effort"] as? String, "max")

    let off = try json(CreateMessageRequest(model: "deepseek-v4-pro", system: "", messages: [], thinking: false,
                                            effort: .max, tools: [], title: nil))
    try checkEqual((off["thinking"] as? [String: Any])?["type"] as? String, "disabled")
    try check(off["output_config"] == nil, "output_config must be omitted when DeepThink is off")
}

private func testMessageUsageSafetyTokensDecoding() throws {
    let deltaJSON = """
    {
      "type": "message_delta",
      "delta": { "stop_reason": "end_turn" },
      "usage": {
        "input_tokens": 100,
        "cache_creation_input_tokens": 0,
        "cache_read_input_tokens": 20,
        "output_tokens": 85,
        "output_tokens_details": {
          "safety_tokens": 12
        }
      }
    }
    """
    let event = try checkNotNil(
        MessageStreamEvent.parse(Data(deltaJSON.utf8)),
        "message_delta with output_tokens_details.safety_tokens must parse"
    )
    var reply = makeAssistant(id: "safety-tok-1", status: .streaming, stopReason: nil)
    var blockIndexes: [Int: Int] = [:]
    ReplyLogic.apply(event, to: &reply, now: Date(timeIntervalSince1970: 1_700_000_000), blockIndexes: &blockIndexes)
    try checkEqual(reply.usage?.inputTokens, 100)
    try checkEqual(reply.usage?.cacheReadInputTokens, 20)
    try checkEqual(reply.usage?.outputTokens, 85)
    try checkEqual(reply.usage?.outputTokensDetails?.safetyTokens, 12)

    let encoded = try JSONEncoder().encode(reply.usage!)
    let roundTripped = try JSONDecoder().decode(MessageUsage.self, from: encoded)
    try checkEqual(roundTripped, reply.usage)

    let plainUsageJSON = """
    {
      "input_tokens": 42,
      "cache_creation_input_tokens": 0,
      "cache_read_input_tokens": 0,
      "output_tokens": 17
    }
    """
    let plainUsage = try JSONDecoder().decode(MessageUsage.self, from: Data(plainUsageJSON.utf8))
    try checkEqual(plainUsage.outputTokens, 17)
    try check(plainUsage.outputTokensDetails == nil, "Missing output_tokens_details must decode as nil")
}

private func checkNotNil<T>(_ value: T?, _ message: String = "Expected non-nil value", line: Int = #line) throws -> T {
    guard let value else {
        throw TestFailure(description: "Assertion failed (line \(line)): \(message)")
    }
    return value
}

// MARK: - Runner

@main
struct DeepSeekChatTestRunner {
    static func main() async {
        do {
            try await MainActor.run {
                try testAPIConfigAndSettings()
            }
            print("[PASS] APIConfig + AppSettings + InMemoryKeychainStore")

            try testSSEDecoder()
            print("[PASS] SSEDecoder chunk-vs-byte equivalence (multi-byte UTF-8 + CRLF)")

            try testBranches()
            print("[PASS] Branches tree append + version switch")

            try testReplyLogicAndLayout()
            print("[PASS] ReplyLogic + ReplyLayoutBuilder")

            let mdBench = try await MainActor.run {
                try testIncrementalMarkdownEngine()
            }
            let speedup = mdBench.fullMs / max(0.001, mdBench.incrementalMs)
            print(String(
                format: "[PASS] IncrementalMarkdownEngine (%d bytes, 80 chunks, %d frozen blocks): %.2fms vs %.2fms full (%.1fx faster)",
                mdBench.docBytes, mdBench.frozenCount, mdBench.incrementalMs, mdBench.fullMs, speedup
            ))

            let hlBench = try testMarkdownHighlighter()
            print(String(
                format: "[PASS] MarkdownHighlighter LRU cache: cold=%.2fms (6 renders), warm-120x=%.2fms",
                hlBench.coldMs, hlBench.warmMs
            ))

            try await testSessionRepository()
            print("[PASS] SessionRepository CRUD + file store + atomic replaceAll")

            try await testChatStoreStreamingAndCancellation()
            print("[PASS] ChatStore mock DI streaming (hot/cold isolation) + cancellation + export")

            try testHistoryArchiveRoundTrip()
            print("[PASS] HistoryArchive ZIP export -> import round-trip")

            try await testChatStoreSoftDeleteAndUndo()
            print("[PASS] ChatStore softDelete + undoDelete + delayed permanent commit")

            try await testPinnedSessionMigrationAndGrouping()
            print("[PASS] Pinned session migration + Repository/Store persistence & sort order")

            try await testChatStoreSerializedMutationsRollbackAndBackgroundFlush()
            print("[PASS] ChatStore serialized rename/pin rollback + flushAllForBackground")

            try await testSessionSearchIndexAndFullTextSearch()
            print("[PASS] SQLite FTS5 full-text search (CJK 1/2/3+ chars, snippets, branch reveal, replaceAll)")

            try await MainActor.run {
                try testAPIProfileMigrationIsolationAndSwitching()
            }
            print("[PASS] Multi-API profile migration, Keychain isolation & switching")

            try await testSystemPromptCompositionInStreamRequest()
            print("[PASS] Custom system prompt composition & stream request injection")

            try testDraftPersistenceRoundTripAndCleanup()
            print("[PASS] DraftPersistence atomic round-trip + blank trimming + empty cleanup")

            try await testSessionSystemPromptOverrideAndExportBuilder()
            print("[PASS] Per-session systemPrompt override + Markdown/PDF HTML export builder")

            try testDeepLinkParsing()
            print("[PASS] DeepLink URL scheme parsing (new/session/settings & validation)")

            try await testSessionRepositorySpotlightHooks()
            print("[PASS] SessionRepository -> SpotlightIndexing lifecycle hooks")

            try await testSoftDeleteDuringStreamingAndUndoPreservesContent()
            print("[PASS] Soft delete during streaming + undo preserves in-flight reply")

            try await testPerSessionModelThinkingSearchIsolationAndRetryOverride()
            print("[PASS] Per-session model/thinking/search isolation + retry override model")

            try await testLegacySessionSwitchesFallbackAndOverride()
            print("[PASS] Legacy session model/thinking/search fallback & explicit override")

            try testTypographyMetricsMathPlaceholderAndCitationPunctuation()
            print("[PASS] Math placeholder metrics sizing & citation punctuation spacing")

            try await testBackgroundGenerationNotificationAndInterruptionContinue()
            print("[PASS] Background generation notifications, interruption flag & continue + preview backfill")

            try await testWindowRoutingPolicyNotificationPrimerAndPerWindowToast()
            print("[PASS] WindowRoutingPolicy single-window routing, per-window delete toast & notification primer")

            try await testSharedHandoffStoreAndAskDeepSeekRunner()
            print("[PASS] SharedHandoffStore package round-trip & AskDeepSeekRunner intent execution")

            try await testPerWindowNewChatDraftsExternalEntriesAndOnboarding()
            print("[PASS] Per-window new-chat draft isolation, non-overwriting external entries & foreground onboarding")

            try testShareHandoffPartialImportTransparentPNGAndCrashRecovery()
            print("[PASS] Share handoff partial batch (10 JPG + oversized + transparent PNG) & mid-import crash recovery")

            try await testShortcutsTimeoutAndColdStartNotificationRouting()
            print("[PASS] Shortcuts DeepThink timeout error mapping & cold-start single-window notification routing")

            try await testRemoteMarkdownImagePolicyLoaderAndPDFExport()
            print("[PASS] Remote Markdown image tap-to-load policy, URLProtocol zero-request guard & PDF export safety")

            try await testSameHostFaviconPolicyAndRedirectBlocking()
            print("[PASS] Same-host favicon policy, ephemeral session & blocked cross-host redirects")

            try testWebRenderCSPPolicy()
            print("[PASS] Offline Mermaid & KaTeX CSP + bundle allowlist policy")

            try testSearchSnippetsStripMarkdownAndChineseSummarySpacing()
            print("[PASS] Search snippet separators, word-boundary truncation & code/$5/__init__ fallback")

            try testMessageUsageSafetyTokensDecoding()
            print("[PASS] MessageUsage output_tokens_details.safety_tokens decoding + ReplyLogic propagation")

            try testModelLineupAndThinkingEffortEncoding()
            print("[PASS] Model lineup (flash / v4-pro), legacy id mapping & output_config.effort encoding")

            print("ALL 36 TEST SUITES PASSED")
        } catch {
            fputs("TEST FAILURE: \(error)\n", stderr)
            exit(1)
        }
    }
}
