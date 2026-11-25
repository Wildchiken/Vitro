#if DEBUG
import Foundation
import SwiftUI

/// Thread-safe synchronous file backing store shared with `PreviewSessionRepository.loadFileSync`.
private final class LockedPreviewFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func set(_ data: Data?, forKey id: String) {
        lock.lock()
        defer { lock.unlock() }
        storage[id] = data
    }

    func get(_ id: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return storage[id]
    }

    func replaceAll(with files: [StoredFile]) {
        lock.lock()
        defer { lock.unlock() }
        storage = Dictionary(files.map { ($0.id, $0.data) }, uniquingKeysWith: { _, last in last })
    }
}

/// Pure in-memory `SessionPersisting` implementation for Xcode Previews and UI harnesses.
actor PreviewSessionRepository: SessionPersisting {
    private var sessions: [String: Session]
    private let files: LockedPreviewFiles

    init(sessions: [Session] = [], files: [StoredFile] = []) {
        self.sessions = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let mirror = LockedPreviewFiles()
        mirror.replaceAll(with: files)
        self.files = mirror
    }

    func loadSummaries() async throws -> [SessionSummary] {
        sessions.values.map(\.summary).sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func loadSession(_ id: String) async throws -> Session? {
        sessions[id]
    }

    func save(_ session: Session, files newFiles: [StoredFile]) async throws {
        sessions[session.id] = session
        for file in newFiles {
            files.set(file.data, forKey: file.id)
        }
    }

    func rename(_ id: String, title: String) async throws {
        guard var session = sessions[id] else { return }
        session.title = title
        sessions[id] = session
    }

    func setPinned(_ id: String, pinned: Bool) async throws {
        guard var session = sessions[id] else { return }
        session.pinned = pinned
        sessions[id] = session
    }

    func delete(_ id: String) async throws {
        sessions.removeValue(forKey: id)
    }

    func loadFile(_ id: String) async -> Data? {
        files.get(id)
    }

    nonisolated func loadFileSync(_ id: String) -> Data? {
        files.get(id)
    }

    func loadAllSessions() async throws -> [Session] {
        sessions.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    func replaceAll(sessions newSessions: [Session], files newFiles: [StoredFile]) async throws -> [SessionSummary] {
        sessions = Dictionary(newSessions.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        files.replaceAll(with: newFiles)
        return newSessions.map(\.summary).sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return $0.updatedAt > $1.updatedAt
        }
    }

    func searchSessions(query: String) async throws -> [SessionSearchHit] {
        SessionSearchIndex.searchInMemory(sessions: Array(sessions.values), query: query)
    }
}

/// Deterministic SSE client double for interactive previews without network access.
struct PreviewDeepSeekClient: DeepSeekClientProtocol, Sendable {
    var replayDelayMs: UInt64 = 45

    func verifyAPIKey(_ config: APIConfig) async throws -> [String] {
        await AppSettings.presetModels
    }

    func fetchBalance(_ config: APIConfig) async throws -> AccountBalance {
        AccountBalance(isAvailable: true, balanceInfos: [
            BalanceInfo(currency: "CNY", totalBalance: "28.40", grantedBalance: "0.00", toppedUpBalance: "28.40")
        ])
    }

    func uploadFile(
        _ config: APIConfig,
        data: Data,
        filename: String,
        mimeType: String,
        purpose: FilePurpose?
    ) async throws -> FileObject {
        FileObject(id: "preview-\(UUID().uuidString.prefix(8))", sizeBytes: data.count, filename: filename, mimeType: mimeType)
    }

    func deleteFile(_ config: APIConfig, fileId: String) async throws {}

    func streamMessage(_ config: APIConfig, body: CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error> {
        let delay = replayDelayMs
        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.messageStart(
                    id: "preview-msg-\(UUID().uuidString.prefix(6))",
                    usage: MessageUsage(inputTokens: 48, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 0)
                ))
                continuation.yield(.contentBlockStart(index: 0, block: .thinking("", signature: nil)))
                let thoughts = [
                    "先梳理问题的核心假设，",
                    "再给出代码与复杂度对比。"
                ]
                for chunk in thoughts {
                    try? await Task.sleep(for: .milliseconds(delay))
                    continuation.yield(.contentBlockDelta(index: 0, delta: .thinking(chunk)))
                }
                continuation.yield(.contentBlockStop(index: 0))
                continuation.yield(.contentBlockStart(index: 1, block: .text("", citations: nil)))
                let chunks = [
                    "在狭义相对论中，静质量与能量的关系由经典方程 ",
                    "$E = mc^2$",
                    " 给出。\n\n```swift\nfunc energy(massKg: Double) -> Double {\n    let c = 299_792_458.0\n    return massKg * c * c\n}\n```\n\n",
                    "- 计算时间复杂度为 `O(1)`。\n- 保持所有物理量使用国际单位制。"
                ]
                for chunk in chunks {
                    try? await Task.sleep(for: .milliseconds(delay))
                    continuation.yield(.contentBlockDelta(index: 1, delta: .text(chunk)))
                }
                continuation.yield(.contentBlockStop(index: 1))
                continuation.yield(.messageDelta(
                    stopReason: .endTurn,
                    title: body.title?.enabled == true ? "Preview Reply" : nil,
                    usage: MessageUsage(inputTokens: 48, cacheCreationInputTokens: 0, cacheReadInputTokens: 24, outputTokens: 96)
                ))
                continuation.yield(.messageStop)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func transcribe(_ config: APIConfig, audio: Data, filename: String, mimeType: String) async throws -> String {
        "Preview transcription"
    }

    func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

@MainActor
extension AppContainer {
    /// Creates an isolated, self-contained `AppContainer` pre-seeded with realistic rich fixtures.
    static func preview(
        hasAPIKey: Bool = true,
        activeSessionIndex: Int? = 0,
        locale: AppLocale = .zhCN,
        theme: ThemePreference = .system,
        emptySessions: Bool = false
    ) -> AppContainer {
        AppSettings.shared.locale = locale
        let suiteName = "org.vitrochat.app.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let keychain = InMemoryKeychainStore(hasAPIKey ? ["chat-demo:api-key": "sk-preview-deepseek-0123456789abcdef"] : [:])
        let settings = AppSettings(defaults: defaults, keychain: keychain)
        settings.locale = locale
        settings.theme = theme
        settings.thinking = false
        settings.search = false
        settings.hasSeenOnboarding = true
        if hasAPIKey {
            settings.accountBalance = AccountBalance(isAvailable: true, balanceInfos: [
                BalanceInfo(currency: "CNY", totalBalance: "28.40", grantedBalance: "0.00", toppedUpBalance: "28.40")
            ])
        }

        let client = PreviewDeepSeekClient()
        let sessions = emptySessions ? [] : PreviewFixtures.sampleSessions(locale: locale)
        let repository = PreviewSessionRepository(sessions: sessions)
        let uploads = UploadManager(client: client, settings: settings)
        let drafts = DraftStore(uploads: uploads, persistence: nil)
        let readAloud = ReadAloudController(client: client, settings: settings)

        let container = AppContainer(
            client: client,
            repository: repository,
            settings: settings,
            uploads: uploads,
            drafts: drafts,
            readAloud: readAloud,
            backgroundCoordinator: NoopBackgroundGenerationCoordinator()
        )

        let activeId: String? = activeSessionIndex.flatMap { idx in
            sessions.indices.contains(idx) ? sessions[idx].id : nil
        }
        container.chatStore.seedForPreview(sessions: sessions, activeId: activeId)
        return container
    }
}

enum PreviewFixtures {
    static let sampleSources: [WebSearchResult] = [
        WebSearchResult(
            title: "Swift Concurrency Structured Task Groups — Apple Developer Documentation",
            url: "https://developer.apple.com/documentation/swift/withthrowingtaskgroup",
            snippet: "Execute dynamic child tasks safely with automatic cancellation propagation.",
            siteName: "developer.apple.com",
            pageAge: "2026-09-12T10:00:00Z"
        ),
        WebSearchResult(
            title: "DeepSeek R1 Technical Report & Reasoning Architecture",
            url: "https://api-docs.deepseek.com/news/news250120",
            snippet: "Reinforcement learning incentivizes verifiable multi-step reasoning chains.",
            siteName: "api-docs.deepseek.com",
            pageAge: "2026-10-04T08:30:00Z"
        ),
        WebSearchResult(
            title: "Mass–energy equivalence - Wikipedia",
            url: "https://en.wikipedia.org/wiki/Mass%E2%80%93energy_equivalence",
            snippet: "In physics, mass–energy equivalence is the relationship between mass and energy in a system's rest frame.",
            siteName: "en.wikipedia.org",
            pageAge: "2026-08-19T14:20:00Z"
        )
    ]

    static func sampleSessions(now: Date = Date(), locale: AppLocale = .zhCN) -> [Session] {
        [
            richSession(now: now, locale: locale),
            multiTurnAndErrorSession(now: now.addingTimeInterval(-86_400), locale: locale),
            olderSession(now: now.addingTimeInterval(-5 * 86_400), locale: locale),
            legacyThinkingSession(now: now.addingTimeInterval(-2 * 86_400), locale: locale),
            interruptedSession(now: now.addingTimeInterval(-3 * 86_400), locale: locale)
        ]
    }

    static func richSession(now: Date = Date(), locale: AppLocale = .zhCN) -> Session {
        let isEnglish = (locale == .enUS)
        let userId = "preview-u-1"
        let altReplyId = "preview-a-1a"
        let mainReplyId = "preview-a-1b"
        let searchCallId = "srvtoolu_s_1_preview001"

        let citation = TextCitation(url: sampleSources[2].url, title: sampleSources[2].title)
        let richMarkdown = isEnglish
            ? """
            Mass–energy equivalence links rest mass directly to energy through $E = mc^2$[citation:1], where $c$ is the speed of light in vacuum.

            Below is a thread-safe asynchronous cache built with Swift concurrency:

            ```swift
            actor ResponseCache {
                private var entries: [String: String] = [:]

                func value(for key: String) -> String? {
                    entries[key]
                }

                func store(_ value: String, forKey cacheKey: String, ttlSeconds: Double = 300, overwriteExisting: Bool = true) {
                    entries[cacheKey] = value
                }
            }
            ```

            | Metric | Before | After |
            | :--- | ---: | ---: |
            | Contrast Ratio | 2.8:1 | 4.8:1 |
            | Min Touch Target | 32×34 pt | 44×44 pt |
            | Dynamic Type | Partial | Full AX3 |
            """
            : """
            质能等价揭示了质量与能量的内在统一：静质量在参考系静止时的能量满足行内公式 $E = mc^2$[citation:1]，其中 $c$ 为真空光速。

            下面是线程安全的异步缓存示例（4 空格缩进与 Xcode 配色对齐）：

            ```swift
            actor ResponseCache {
                private var entries: [String: String] = [:]

                func value(for key: String) -> String? {
                    entries[key]
                }

                func store(_ value: String, forKey cacheKey: String, ttlSeconds: Double = 300, overwriteExisting: Bool = true) {
                    entries[cacheKey] = value
                }
            }
            ```

            | 指标 | 优化前 | 优化后 |
            | :--- | ---: | ---: |
            | 对比度 | 2.8:1 | 4.8:1 |
            | 最小点击热区 | 32×34 pt | 44×44 pt |
            | 动态字体支持 | 部分支持 | AX3 全适配 |
            """

        let user = UserMessage(
            id: userId,
            content: isEnglish
                ? "Summarize mass–energy equivalence intuitively, and include a Swift actor cache example with a metrics table."
                : "用直观的话总结质能方程，并给出一个 Swift actor 缓存例子与指标对比表。",
            files: [],
            createdAt: now.addingTimeInterval(-90),
            parentId: nil,
            selectedChildId: mainReplyId
        )

        let altReply = AssistantMessage(
            id: altReplyId,
            createdAt: now.addingTimeInterval(-82),
            model: "deepseek-flash",
            thinking: true,
            search: false,
            prefix: true,
            status: .done,
            blocks: [
                .thinking(ThinkingPart(
                    thinking: isEnglish ? "Draft a concise first pass." : "整理初版简洁回答。",
                    startedAt: now.addingTimeInterval(-86),
                    endedAt: now.addingTimeInterval(-83)
                )),
                .text(TextPart(text: isEnglish
                    ? "Short version: $E = mc^2$ states that rest mass carries proportional energy."
                    : "简要版：$E = mc^2$ 表示静质量所蕴含的能量与质量成正比。"))
            ],
            stopReason: .endTurn,
            usage: MessageUsage(inputTokens: 120, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 48),
            parentId: userId,
            selectedChildId: nil
        )

        let mainReply = AssistantMessage(
            id: mainReplyId,
            createdAt: now.addingTimeInterval(-60),
            model: "deepseek-flash",
            thinking: true,
            search: true,
            prefix: true,
            status: .done,
            blocks: [
                .serverToolUse(ServerToolUseBlock(
                    id: searchCallId,
                    name: "deepseek_web_search",
                    input: .search(query: "E = mc^2 DeepSeek Swift actor", queries: ["mass energy equivalence", "Swift actor cache"]),
                    kind: .search
                )),
                .webSearchToolResult(WebSearchToolResultBlock(
                    toolUseId: searchCallId,
                    content: sampleSources.map { .result($0) },
                    kind: .search
                )),
                .thinking(ThinkingPart(
                    thinking: isEnglish
                        ? "Cross-check the physical definition of $E = mc^2$ from web sources, build a race-free Swift actor cache snippet, and summarize key metrics in a Markdown table."
                        : "首先结合联网资料核对 $E = mc^2$ 的物理定义，随后构建使用 `actor` 的零数据竞争缓存片段，并用 Markdown 表格汇总关键指标。",
                    startedAt: now.addingTimeInterval(-68),
                    endedAt: now.addingTimeInterval(-64)
                )),
                .text(TextPart(text: richMarkdown, citations: [citation]))
            ],
            stopReason: .endTurn,
            usage: MessageUsage(inputTokens: 320, cacheCreationInputTokens: 0, cacheReadInputTokens: 128, outputTokens: 284),
            parentId: userId,
            selectedChildId: nil
        )

        return Session(
            id: "preview-session-rich",
            title: isEnglish ? "Mass–Energy Equivalence & Swift Actor Cache" : "质能等价与 Swift Actor 缓存设计",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(user), .assistant(altReply), .assistant(mainReply)],
            rootMessageId: userId,
            pinned: true,
            model: "deepseek-flash",
            thinking: false,
            search: false
        )
    }

    static func multiTurnAndErrorSession(now: Date, locale: AppLocale = .zhCN) -> Session {
        let isEnglish = (locale == .enUS)
        let u1 = UserMessage(id: "p2-u1", content: isEnglish ? "Where should Liquid Glass end and solid content surfaces begin?" : "对比 Liquid Glass 浮层与实底内容层的设计边界？", files: [], createdAt: now.addingTimeInterval(-300), parentId: nil, selectedChildId: "p2-a1")
        let a1 = AssistantMessage(
            id: "p2-a1",
            createdAt: now.addingTimeInterval(-290),
            model: "deepseek-chat",
            thinking: false,
            search: false,
            prefix: true,
            status: .done,
            blocks: [.text(TextPart(text: isEnglish
                ? "Reserve Liquid Glass for floating navigation chrome, composers, and overlays; keep bubbles, code blocks, and tables on solid surfaces for crisp contrast."
                : "导航栏、输入框、Toast 与抽屉作为浮在内容上的控件层使用玻璃；消息气泡、代码块与表格保持实底以保障阅读对比度。"))],
            stopReason: .endTurn,
            parentId: u1.id,
            selectedChildId: "p2-u2"
        )
        let u2 = UserMessage(id: "p2-u2", content: isEnglish ? "Check the status of that previous request" : "帮我检查刚才那段请求的响应状态", files: [], createdAt: now.addingTimeInterval(-120), parentId: a1.id, selectedChildId: "p2-a2")
        let a2 = AssistantMessage(
            id: "p2-a2",
            createdAt: now.addingTimeInterval(-110),
            model: "deepseek-chat",
            thinking: false,
            search: false,
            prefix: false,
            status: .error,
            blocks: [],
            error: ReplyError(kind: .http, message: "Rate limit exceeded", status: 429),
            parentId: u2.id,
            selectedChildId: nil
        )

        return Session(
            id: "preview-session-multiturn",
            title: isEnglish ? "Liquid Glass Layering & Rate-Limit Check" : "Liquid Glass 层级规范与限流测试",
            createdAt: now.addingTimeInterval(-320),
            updatedAt: now,
            messages: [.user(u1), .assistant(a1), .user(u2), .assistant(a2)],
            rootMessageId: u1.id,
            model: "deepseek-chat",
            thinking: false,
            search: false
        )
    }

    static func olderSession(now: Date, locale: AppLocale = .zhCN) -> Session {
        let isEnglish = (locale == .enUS)
        let u1 = UserMessage(id: "p3-u1", content: isEnglish ? "Compare a 5-day Tokyo vs Kyoto itinerary" : "对比东京和京都五日行程安排", files: [], createdAt: now.addingTimeInterval(-60), parentId: nil, selectedChildId: "p3-a1")
        let a1 = AssistantMessage(
            id: "p3-a1",
            createdAt: now,
            model: "deepseek-chat",
            thinking: false,
            search: false,
            prefix: true,
            status: .done,
            blocks: [.text(TextPart(text: isEnglish
                ? "Tokyo shines for contemporary architecture and museums, while Kyoto rewards unhurried walks across temple gardens and historic alleys."
                : "东京适合现代城市建筑与美术馆探索，京都则以寺社庭园和慢节奏步行街区见长。"))],
            stopReason: .endTurn,
            parentId: u1.id,
            selectedChildId: nil
        )
        return Session(
            id: "preview-session-older",
            title: isEnglish ? "5-Day Tokyo vs Kyoto Itinerary" : "东京与京都五日行程规划",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(u1), .assistant(a1)],
            rootMessageId: u1.id
        )
    }

    static func legacyThinkingSession(now: Date, locale: AppLocale = .zhCN) -> Session {
        let isEnglish = (locale == .enUS)
        let u1 = UserMessage(
            id: "legacy-u1",
            content: isEnglish ? "Why can't distributed systems guarantee all three CAP properties simultaneously?" : "为什么分布式系统难以同时满足 CAP 三要素？",
            files: [],
            createdAt: now.addingTimeInterval(-90),
            parentId: nil,
            selectedChildId: "legacy-a1"
        )
        let a1 = AssistantMessage(
            id: "legacy-a1",
            createdAt: now,
            model: "deepseek-reasoner",
            thinking: true,
            search: true,
            prefix: true,
            status: .done,
            blocks: [
                .thinking(ThinkingPart(
                    thinking: isEnglish
                        ? "Distinguish partition degradation modes: CP rejects uncoordinated writes while AP serves potentially stale local state."
                        : "先区分网络分区发生时的两类退化策略：CP 拒绝非一致写入，AP 允许局部旧值返回。",
                    startedAt: now.addingTimeInterval(-12),
                    endedAt: now.addingTimeInterval(-4)
                )),
                .text(TextPart(text: isEnglish
                    ? "During a network partition (P), a distributed store must choose between strong consistency (C) and high availability (A)."
                    : "在分布式存储中，一旦发生网络分区（P），节点必须在强一致性（C）与高可用性（A）之间做出取舍。"))
            ],
            stopReason: .endTurn,
            usage: MessageUsage(inputTokens: 86, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 112),
            parentId: u1.id,
            selectedChildId: nil
        )
        return Session(
            id: "preview-session-legacy",
            title: isEnglish ? "CAP Theorem DeepThink Trade-offs" : "CAP 定理历史深度思考会话",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(u1), .assistant(a1)],
            rootMessageId: u1.id
        )
    }

    static func interruptedSession(now: Date, locale: AppLocale = .zhCN) -> Session {
        let isEnglish = (locale == .enUS)
        let u1 = UserMessage(
            id: "interrupt-u1",
            content: isEnglish ? "Summarize cancellation propagation in Swift Concurrency TaskGroup." : "请详细总结 Swift Concurrency 中 TaskGroup 的取消传播机制。",
            files: [],
            createdAt: now.addingTimeInterval(-90),
            parentId: nil,
            selectedChildId: "interrupt-a1"
        )
        let a1 = AssistantMessage(
            id: "interrupt-a1",
            createdAt: now,
            model: "deepseek-reasoner",
            thinking: true,
            search: false,
            prefix: true,
            status: .stopped,
            blocks: [
                .thinking(ThinkingPart(
                    thinking: isEnglish
                        ? "Trace cascading cancellation when a parent task cancels or a child throws inside a throwing task group."
                        : "梳理结构化任务组在父任务取消或任一子任务抛出错误时的级联传播。",
                    startedAt: now.addingTimeInterval(-20),
                    endedAt: now.addingTimeInterval(-11)
                )),
                .text(TextPart(text: isEnglish
                    ? "In structured concurrency, `withThrowingTaskGroup` automatically propagates parent cancellation to all unfinished child tasks:"
                    : "在结构化并发中，`withThrowingTaskGroup` 会把父任务的取消状态自动传播到所有尚未完成的子任务："))
            ],
            stopReason: nil,
            usage: MessageUsage(inputTokens: 64, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 58),
            parentId: u1.id,
            selectedChildId: nil,
            interruptedByBackground: true
        )
        return Session(
            id: "preview-session-interrupted",
            title: isEnglish ? "TaskGroup Cancellation & Recovery" : "TaskGroup 取消传播（后台中断示例）",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(u1), .assistant(a1)],
            rootMessageId: u1.id,
            model: "deepseek-reasoner",
            thinking: true,
            search: false
        )
    }

    static var sampleAttachments: [FileAttachment] {
        [
            FileAttachment(id: "preview-att-1", serverId: "srv-1", name: "architecture.png", size: 24_576, isImage: true, mimeType: "image/png"),
            FileAttachment(id: "preview-att-2", serverId: "srv-2", name: "spec.pdf", size: 128_000, isImage: false, mimeType: "application/pdf")
        ]
    }

    static var samplePendingFiles: [PendingFile] {
        let thumb = UIImage(systemName: "photo")
        let pngData = thumb?.pngData() ?? Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let pdfData = Data("%PDF-1.4\n%Preview".utf8)
        return [
            PendingFile(name: "architecture.png", data: pngData, mimeType: "image/png", thumbnail: thumb),
            PendingFile(name: "spec.pdf", data: pdfData, mimeType: "application/pdf", thumbnail: nil)
        ]
    }

    static var sampleUserMessage: UserMessage {
        UserMessage(
            id: "preview-u-sample",
            content: "用直观的话总结质能方程，并给出一个 Swift actor 缓存例子。",
            files: [sampleAttachments[0]],
            createdAt: Date(),
            parentId: nil,
            selectedChildId: "preview-a-finished"
        )
    }

    static var sampleAssistantFinished: AssistantMessage {
        let session = richSession(now: Date())
        if case .assistant(let msg) = session.messages.last {
            return msg
        }
        return sampleAssistantRefusal
    }

    static var sampleAssistantStreaming: AssistantMessage {
        let now = Date()
        return AssistantMessage(
            id: "preview-a-streaming",
            createdAt: now,
            model: "deepseek-reasoner",
            thinking: true,
            search: true,
            prefix: true,
            status: .streaming,
            blocks: [
                .serverToolUse(ServerToolUseBlock(
                    id: "preview-stream-search",
                    name: "deepseek_web_search",
                    input: .search(query: "Swift 6 structured concurrency", queries: ["Swift 6 TaskGroup"]),
                    kind: .search
                )),
                .webSearchToolResult(WebSearchToolResultBlock(
                    toolUseId: "preview-stream-search",
                    content: Array(sampleSources.prefix(2)).map { .result($0) },
                    kind: .search
                )),
                .thinking(ThinkingPart(
                    thinking: "正在整理结构化并发与隔离域的关键约束…",
                    startedAt: now.addingTimeInterval(-3),
                    endedAt: nil
                )),
                .text(TextPart(text: "在 Swift 6 中，actor 通过串行执行保护可变状态"))
            ],
            parentId: "preview-u-sample",
            selectedChildId: nil
        )
    }

    static var sampleAssistantError: AssistantMessage {
        AssistantMessage(
            id: "preview-a-error",
            createdAt: Date(),
            model: "deepseek-chat",
            thinking: false,
            search: false,
            prefix: false,
            status: .error,
            blocks: [],
            error: ReplyError(kind: .http, message: "Rate limit exceeded", status: 429),
            parentId: "preview-u-sample",
            selectedChildId: nil
        )
    }

    static var sampleAssistantRefusal: AssistantMessage {
        AssistantMessage(
            id: "preview-a-refusal",
            createdAt: Date(),
            model: "deepseek-chat",
            thinking: false,
            search: false,
            prefix: false,
            status: .done,
            blocks: [.text(TextPart(text: "抱歉，该请求涉及安全边界，我无法协助完成。"))],
            stopReason: .refusal,
            parentId: "preview-u-sample",
            selectedChildId: nil
        )
    }
}
#endif
