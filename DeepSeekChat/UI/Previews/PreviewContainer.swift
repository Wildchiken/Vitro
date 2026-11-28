#if DEBUG
import Foundation
import SwiftUI
import WebKit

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
    var includeBalance: Bool = true

    func verifyAPIKey(_ config: APIConfig) async throws -> [String] {
        await AppSettings.presetModels
    }

    func fetchBalance(_ config: APIConfig) async throws -> AccountBalance {
        guard includeBalance else {
            return AccountBalance(isAvailable: false, balanceInfos: [])
        }
        return AccountBalance(isAvailable: true, balanceInfos: [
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
        emptySessions: Bool = false,
        showcase: Bool = false,
        remoteImageCheck: Bool = false,
        mathBenchmark: Bool = false
    ) -> AppContainer {
        AppSettings.shared.locale = locale
        let suiteName = "io.github.wildchiken.vitro.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let keychain = InMemoryKeychainStore(hasAPIKey ? ["chat-demo:api-key": "sk-preview-deepseek-0123456789abcdef"] : [:])
        let settings = AppSettings(defaults: defaults, keychain: keychain)
        settings.locale = locale
        settings.theme = theme
        settings.thinking = false
        settings.search = false
        settings.hasSeenOnboarding = true
        if hasAPIKey && !showcase {
            settings.accountBalance = AccountBalance(isAvailable: true, balanceInfos: [
                BalanceInfo(currency: "CNY", totalBalance: "28.40", grantedBalance: "0.00", toppedUpBalance: "28.40")
            ])
        }

        let client = PreviewDeepSeekClient(includeBalance: !showcase)
        let sessions: [Session]
        if mathBenchmark {
            sessions = [PreviewFixtures.mathBenchmarkSession()]
        } else if remoteImageCheck {
            sessions = [PreviewFixtures.remoteImageCheckSession(locale: locale)]
        } else if emptySessions {
            sessions = []
        } else if showcase {
            sessions = PreviewFixtures.showcaseSessions(locale: locale)
        } else {
            sessions = PreviewFixtures.sampleSessions(locale: locale)
        }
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

    /// Everyday user conversations with short, non-truncating titles for public screenshots (no internal metrics).
    static func showcaseSessions(now: Date = Date(), locale: AppLocale = .zhCN) -> [Session] {
        [
            showcaseWeekendTripSession(now: now, locale: locale),
            showcaseWavePhysicsSession(now: now.addingTimeInterval(-3600), locale: locale),
            showcaseCodeReviewSession(now: now.addingTimeInterval(-86_400), locale: locale),
            showcaseSkyBlueSession(now: now.addingTimeInterval(-3 * 86_400), locale: locale),
            showcaseCoffeeSession(now: now.addingTimeInterval(-6 * 86_400), locale: locale)
        ]
    }

    /// Formula-heavy reply (24 inline + 6 display) used to time KaTeX rendering (`-previewMathBenchmark`).
    static func mathBenchmarkSession(now: Date = Date()) -> Session {
        let uId = "math-bench-u1"
        let aId = "math-bench-a1"
        let user = UserMessage(id: uId, content: "推导高斯积分并给出几个相关公式", files: [],
                               createdAt: now.addingTimeInterval(-30), parentId: nil, selectedChildId: aId)
        let text = #"""
        设 $I = \int_{-\infty}^{\infty} e^{-x^2}\,dx$，考虑 $I^2$：

        $$I^2 = \int_{-\infty}^{\infty}\int_{-\infty}^{\infty} e^{-(x^2+y^2)}\,dx\,dy$$

        换成极坐标 $x = r\cos\theta$、$y = r\sin\theta$，面积元 $dx\,dy = r\,dr\,d\theta$：

        $$I^2 = \int_0^{2\pi}\int_0^{\infty} e^{-r^2} r\,dr\,d\theta = \pi$$

        所以 $I = \sqrt{\pi}$。推广到 $\int e^{-ax^2}dx = \sqrt{\pi / a}$（$a > 0$），
        正态分布 $\mathcal{N}(\mu, \sigma^2)$ 的密度为

        $$f(x) = \frac{1}{\sigma\sqrt{2\pi}} \exp\left(-\frac{(x-\mu)^2}{2\sigma^2}\right)$$

        常用结论：$E[X] = \mu$，$\operatorname{Var}(X) = \sigma^2$，$E[X^2] = \mu^2 + \sigma^2$，
        矩母函数 $M(t) = e^{\mu t + \sigma^2 t^2 / 2}$，特征函数 $\varphi(t) = e^{i\mu t - \sigma^2 t^2/2}$。

        相关的伽马函数 $\Gamma(z) = \int_0^\infty t^{z-1}e^{-t}dt$ 满足 $\Gamma(\tfrac12) = \sqrt{\pi}$、
        $\Gamma(n+1) = n!$ 以及 $\Gamma(z+1) = z\,\Gamma(z)$。斯特林公式：

        $$n! \sim \sqrt{2\pi n}\left(\frac{n}{e}\right)^n$$

        欧拉恒等式 $e^{i\pi} + 1 = 0$，泰勒展开 $e^x = \sum_{k=0}^{\infty} \frac{x^k}{k!}$，
        巴塞尔问题 $\sum_{n=1}^{\infty} \frac{1}{n^2} = \frac{\pi^2}{6}$，
        沃利斯乘积 $\prod_{n=1}^{\infty} \frac{4n^2}{4n^2-1} = \frac{\pi}{2}$。

        $$\zeta(s) = \sum_{n=1}^{\infty} \frac{1}{n^s} = \prod_{p} \frac{1}{1-p^{-s}}$$

        最后，误差函数 $\operatorname{erf}(x) = \frac{2}{\sqrt{\pi}}\int_0^x e^{-t^2}dt$，
        满足 $\operatorname{erf}(\infty) = 1$、$\operatorname{erf}(-x) = -\operatorname{erf}(x)$。

        $$\begin{pmatrix} a & b \\ c & d \end{pmatrix}^{-1} = \frac{1}{ad-bc}\begin{pmatrix} d & -b \\ -c & a \end{pmatrix}$$
        """#
        let reply = AssistantMessage(id: aId, createdAt: now, model: "deepseek-flash", thinking: false, search: false,
                                     prefix: true, status: .done, blocks: [.text(TextPart(text: text))],
                                     stopReason: .endTurn, parentId: uId, selectedChildId: nil)
        return Session(id: "preview-math-benchmark", title: "高斯积分", createdAt: now.addingTimeInterval(-30),
                       updatedAt: now, messages: [.user(user), .assistant(reply)], rootMessageId: uId)
    }

    static func remoteImageCheckSession(now: Date = Date(), locale: AppLocale = .enUS) -> Session {
        let uId = "remote-img-u1"
        let aId = "remote-img-a1"
        let user = UserMessage(
            id: uId,
            content: locale == .zhCN ? "展示架构图链接" : "Show the architecture diagram link",
            files: [],
            createdAt: now.addingTimeInterval(-30),
            parentId: nil,
            selectedChildId: aId
        )
        let reply = AssistantMessage(
            id: aId,
            createdAt: now,
            model: "deepseek-flash",
            thinking: false,
            search: false,
            prefix: true,
            status: .done,
            blocks: [.text(TextPart(text: """
            Here is the requested diagram:

            ![Architecture diagram](https://cdn.example.invalid/diagram.png)

            ![Insecure pixel](http://insecure.example.invalid/pixel.png)
            """))],
            stopReason: .endTurn,
            parentId: uId,
            selectedChildId: nil
        )
        return Session(
            id: "preview-remote-image-check",
            title: "Remote Images",
            createdAt: now.addingTimeInterval(-30),
            updatedAt: now,
            messages: [.user(user), .assistant(reply)],
            rootMessageId: uId
        )
    }

    private static func showcaseWeekendTripSession(now: Date, locale: AppLocale) -> Session {
        let isEnglish = (locale == .enUS)
        let uId = "show-trip-u1"
        let altId = "show-trip-a1"
        let mainId = "show-trip-a2"
        let u2Id = "show-trip-u2"
        let a3Id = "show-trip-a3"

        let user = UserMessage(
            id: uId,
            content: isEnglish
                ? "Plan a relaxed 2-day Kyoto weekend with scenic walks and coffee."
                : "帮我安排一个轻松的杭州两日周末游，少打卡、多散步，给一张简明时间表。",
            files: [],
            createdAt: now.addingTimeInterval(-180),
            parentId: nil,
            selectedChildId: mainId
        )

        let altReply = AssistantMessage(
            id: altId,
            createdAt: now.addingTimeInterval(-170),
            model: "deepseek-flash",
            thinking: true,
            search: false,
            prefix: true,
            status: .done,
            blocks: [
                .thinking(ThinkingPart(
                    thinking: isEnglish ? "Outline a compact two-day walking route." : "先整理一版精简的两日步行路线。",
                    startedAt: now.addingTimeInterval(-174),
                    endedAt: now.addingTimeInterval(-171)
                )),
                .text(TextPart(text: isEnglish
                    ? "Day 1: Higashiyama & Philosopher's Path. Day 2: Arashiyama riverside & Kamo River."
                    : "第一天走北山街与杨公堤，第二天逛茶山步道与滨水咖啡馆。"))
            ],
            stopReason: .endTurn,
            parentId: uId,
            selectedChildId: nil
        )

        let replyMarkdown = isEnglish
            ? """
            Split the weekend across two walkable neighborhoods to skip cross-town buses:

            | Window | Area | Plan |
            | :--- | :--- | :--- |
            | Sat AM | Higashiyama | Early Ninenzaka walk & coffee |
            | Sat PM | Nanzen-ji | Philosopher's Path & tea rooms |
            | Sun AM | Arashiyama | Togetsukyo Bridge & river trail |
            | Sun PM | Kamo River | Nishiki Market & sunset walk |

            **Practical tips**
            - Start before 8:30 AM on Saturday; lanes quiet down again after 5:00 PM.
            - Keep an IC card ready for short subway hops between river and temple areas.
            """
            : """
            周末两天不必赶景点，按「西湖西线」和「龙井茶山」两片步行区安排，节奏最舒服：

            | 时段 | 区域 | 推荐安排 |
            | :--- | :--- | :--- |
            | 周六上午 | 北山街 → 孤山 | 避开断桥人流，沿梧桐树荫慢走，顺路喝杯手冲咖啡 |
            | 周六下午 | 茅家埠 → 乌龟潭 | 走木栈道看水鸟与芦苇，傍晚在杨公堤附近吃本帮家常菜 |
            | 周日上午 | 满觉陇 → 龙井村 | 沿茶园石阶轻徒步约 40 分钟，山顶茶室坐一会儿 |
            | 周日下午 | 小河直街 | 逛逛独立书店与运河边老屋，轻松返程 |

            **小贴士**
            - 尽量早于 8:30 到西湖边，光线柔和且游人较少。
            - 跨片区优先乘地铁或骑单车，周末景区沿线打车容易堵车。
            """

        let mainReply = AssistantMessage(
            id: mainId,
            createdAt: now.addingTimeInterval(-120),
            model: "deepseek-flash",
            thinking: true,
            search: false,
            prefix: true,
            status: .done,
            blocks: [
                .thinking(ThinkingPart(
                    thinking: isEnglish
                        ? "Group nearby sights into two walkable days with morning coffee stops and avoid cross-city transit."
                        : "把景点按相邻步行片区拆成两天，优先安静步道并避开周末景区拥堵路段。",
                    startedAt: now.addingTimeInterval(-126),
                    endedAt: now.addingTimeInterval(-122)
                )),
                .text(TextPart(text: replyMarkdown))
            ],
            stopReason: .endTurn,
            usage: MessageUsage(inputTokens: 84, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 218),
            parentId: uId,
            selectedChildId: u2Id
        )

        let followUpUser = UserMessage(
            id: u2Id,
            content: isEnglish
                ? "What if it rains on Sunday morning? Any cozy indoor stops?"
                : "如果周日上午刚好下雨，附近有哪些安静室内去处可以喝咖啡逛书店？",
            files: [],
            createdAt: now.addingTimeInterval(-60),
            parentId: mainId,
            selectedChildId: a3Id
        )

        let followUpMarkdown = isEnglish
            ? """
            Two covered stops along the Kamo corridor keep travel easy in the rain:

            - **Coffee & books**: Browse Okazaki's museum bookshop, then grab a pour-over by Shirakawa canal.
            - **Covered walk**: Hop to Teramachi Arcade for ceramics, stationery, and warm matcha.
            """
            : """
            可以顺着运河和地铁站换成两处室内安排，全程几乎不用淋雨：

            - **上午书店与手冲**：先去小河公园仓房书店翻阅画册，再到隔壁沿河咖啡馆点一杯浅烘手冲看雨景。
            - **午后城市散步**：乘地铁到凤起路站，串逛独立书店与手工器皿店；雨势转小后顺道吃一碗热汤面再返程。
            """

        let followUpReply = AssistantMessage(
            id: a3Id,
            createdAt: now,
            model: "deepseek-flash",
            thinking: false,
            search: false,
            prefix: true,
            status: .done,
            blocks: [.text(TextPart(text: followUpMarkdown))],
            stopReason: .endTurn,
            usage: MessageUsage(inputTokens: 120, cacheCreationInputTokens: 0, cacheReadInputTokens: 64, outputTokens: 142),
            parentId: u2Id,
            selectedChildId: nil
        )

        return Session(
            id: "showcase-session-trip",
            title: isEnglish ? "Kyoto Weekend" : "杭州周末路线",
            createdAt: now.addingTimeInterval(-180),
            updatedAt: now,
            messages: [
                .user(user),
                .assistant(altReply),
                .assistant(mainReply),
                .user(followUpUser),
                .assistant(followUpReply)
            ],
            rootMessageId: uId,
            pinned: true,
            model: "deepseek-flash",
            thinking: false,
            search: false
        )
    }

    private static func showcaseWavePhysicsSession(now: Date, locale: AppLocale) -> Session {
        let isEnglish = (locale == .enUS)
        let uId = "show-wave-u1"
        let aId = "show-wave-a1"

        let user = UserMessage(
            id: uId,
            content: isEnglish
                ? "Why does double-slit light form bright and dark bands?"
                : "为什么光通过双缝会出现明暗干涉条纹？",
            files: [],
            createdAt: now.addingTimeInterval(-90),
            parentId: nil,
            selectedChildId: aId
        )

        let replyMarkdown = isEnglish
            ? """
            Waves from the two slits meet with a path difference: constructive bright bands obey $d \\sin\\theta = m\\lambda$.

            When screen distance $L \\gg d$, bright bands are spaced by $\\Delta y = \\frac{\\lambda L}{d}$.

            ```python
            def fringe_mm(lam_nm, L=1.5, d=0.25e-3):
                return (lam_nm * 1e-9 * L / d) * 1e3

            print(round(fringe_mm(532), 2))
            ```

            | Color | Wavelength | Fringe Gap |
            | :--- | ---: | ---: |
            | Red | 650 nm | 3.90 mm |
            | Green | 532 nm | 3.19 mm |
            """
            : """
            两束光波到达屏幕时存在路程差：波程差为波长整数倍处相互加强形成亮纹，满足 $d \\sin\\theta = m\\lambda$。

            当屏幕距离 $L \\gg d$ 时，相邻亮纹间距约为 $\\Delta y = \\frac{\\lambda L}{d}$。

            ```python
            def fringe_mm(lam_nm, L=1.5, d=0.25e-3):
                return (lam_nm * 1e-9 * L / d) * 1e3

            print(round(fringe_mm(532), 2))
            ```

            | 光色 | 波长 | 条纹间距 |
            | :--- | ---: | ---: |
            | 红光 | 650 nm | 3.90 mm |
            | 绿光 | 532 nm | 3.19 mm |
            """

        let reply = AssistantMessage(
            id: aId,
            createdAt: now.addingTimeInterval(-30),
            model: "deepseek-flash",
            thinking: true,
            search: false,
            prefix: true,
            status: .done,
            blocks: [
                .thinking(ThinkingPart(
                    thinking: isEnglish
                        ? "Connect path difference to constructive interference, derive small-angle spacing, and illustrate with a minimal intensity function."
                        : "从双缝光程差推导相长干涉条件，在小角近似下写出条纹间距，并用简短 Python 计算绿光示例。",
                    startedAt: now.addingTimeInterval(-38),
                    endedAt: now.addingTimeInterval(-34)
                )),
                .text(TextPart(text: replyMarkdown))
            ],
            stopReason: .endTurn,
            usage: MessageUsage(inputTokens: 96, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 240),
            parentId: uId,
            selectedChildId: nil
        )

        return Session(
            id: "showcase-session-wave",
            title: isEnglish ? "Double-Slit Light" : "双缝干涉原理",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(user), .assistant(reply)],
            rootMessageId: uId,
            model: "deepseek-flash",
            thinking: true,
            search: false
        )
    }

    private static func showcaseCodeReviewSession(now: Date, locale: AppLocale) -> Session {
        let isEnglish = (locale == .enUS)
        let uId = "show-code-u1"
        let aId = "show-code-a1"

        let user = UserMessage(
            id: uId,
            content: isEnglish
                ? "Walk me through a clean Swift actor rate limiter and point out what to watch for."
                : "帮我读懂一个简洁的 Swift actor 限流器实现，并指出容易忽略的边界情况。",
            files: [],
            createdAt: now.addingTimeInterval(-90),
            parentId: nil,
            selectedChildId: aId
        )

        let replyMarkdown = isEnglish
            ? """
            A sliding-window `actor` keeps timestamps serialized without manual locks:

            ```swift
            actor RateLimiter {
                private let limit: Int
                private let window: Duration
                private var hits: [ContinuousClock.Instant] = []

                init(limit: Int, window: Duration) {
                    self.limit = limit
                    self.window = window
                }

                func allow() -> Bool {
                    let now = ContinuousClock.now
                    hits.removeAll { now - $0 >= window }
                    guard hits.count < limit else { return false }
                    hits.append(now)
                    return true
                }
            }
            ```

            **What to watch for**
            - **Monotonic clock**: `ContinuousClock` avoids bugs when the system wall clock jumps backward.
            - **No reentrancy gap**: `allow()` has no `await` inside, so checking `hits.count` and appending remain atomic.
            """
            : """
            用 `actor` 维护滑动时间窗口，可以天然串行化状态而无需手写锁：

            ```swift
            actor RateLimiter {
                private let limit: Int
                private let window: Duration
                private var hits: [ContinuousClock.Instant] = []

                init(limit: Int, window: Duration) {
                    self.limit = limit
                    self.window = window
                }

                func allow() -> Bool {
                    let now = ContinuousClock.now
                    hits.removeAll { now - $0 >= window }
                    guard hits.count < limit else { return false }
                    hits.append(now)
                    return true
                }
            }
            ```

            **容易忽略的两点**
            - **单调时钟**：优先用 `ContinuousClock` 而非 `Date()`，避免系统校时回拨导致窗口异常。
            - **避免重入竞态**：`allow()` 内部没有挂起点 `await`，因此计数判断与追加记录天然是原子的。
            """

        let reply = AssistantMessage(
            id: aId,
            createdAt: now,
            model: "deepseek-flash",
            thinking: false,
            search: false,
            prefix: true,
            status: .done,
            blocks: [.text(TextPart(text: replyMarkdown))],
            stopReason: .endTurn,
            usage: MessageUsage(inputTokens: 78, cacheCreationInputTokens: 0, cacheReadInputTokens: 0, outputTokens: 196),
            parentId: uId,
            selectedChildId: nil
        )

        return Session(
            id: "showcase-session-code",
            title: isEnglish ? "Swift Rate Limit" : "Swift 限流器",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(user), .assistant(reply)],
            rootMessageId: uId,
            model: "deepseek-flash",
            thinking: false,
            search: false
        )
    }

    private static func showcaseSkyBlueSession(now: Date, locale: AppLocale) -> Session {
        let isEnglish = (locale == .enUS)
        let uId = "show-sky-u1"
        let aId = "show-sky-a1"

        let user = UserMessage(
            id: uId,
            content: isEnglish ? "Why is the sky blue during the day and orange at sunset?" : "为什么白天天空是蓝色的，而傍晚会变成橘红色？",
            files: [],
            createdAt: now.addingTimeInterval(-60),
            parentId: nil,
            selectedChildId: aId
        )
        let reply = AssistantMessage(
            id: aId,
            createdAt: now,
            model: "deepseek-flash",
            thinking: false,
            search: false,
            prefix: true,
            status: .done,
            blocks: [.text(TextPart(text: isEnglish
                ? "Air molecules scatter shorter blue wavelengths far more strongly than red (Rayleigh scattering). At sunset, sunlight travels through much more atmosphere, leaving mostly warm oranges and reds."
                : "空气分子对波长更短的蓝光散射能力远强于红光（瑞利散射）；到了傍晚，阳光斜穿更厚的大气层，蓝光早已被散射掉，直达眼前的便以红橙色为主。"))],
            stopReason: .endTurn,
            parentId: uId,
            selectedChildId: nil
        )
        return Session(
            id: "showcase-session-sky",
            title: isEnglish ? "Why Sky Is Blue" : "天空为何是蓝的",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(user), .assistant(reply)],
            rootMessageId: uId
        )
    }

    private static func showcaseCoffeeSession(now: Date, locale: AppLocale) -> Session {
        let isEnglish = (locale == .enUS)
        let uId = "show-coffee-u1"
        let aId = "show-coffee-a1"

        let user = UserMessage(
            id: uId,
            content: isEnglish ? "What is a reliable starter recipe for V60 pour-over coffee?" : "新手手冲 V60 咖啡推荐什么粉水比和水温？",
            files: [],
            createdAt: now.addingTimeInterval(-60),
            parentId: nil,
            selectedChildId: aId
        )
        let reply = AssistantMessage(
            id: aId,
            createdAt: now,
            model: "deepseek-flash",
            thinking: false,
            search: false,
            prefix: true,
            status: .done,
            blocks: [.text(TextPart(text: isEnglish
                ? "Start with 15 g medium-fine coffee to 250 ml water (1:16.5) at 92°C: bloom with 35 ml for 30 s, then finish pouring in two steady circles by 2:15."
                : "可以从 15 克中细研磨咖啡粉配 250 毫升水（1:16.5）起步，浅中烘用 92°C 水温，35 毫升闷蒸 30 秒，再分两段注水，总时长控制在 2 分 15 秒左右。"))],
            stopReason: .endTurn,
            parentId: uId,
            selectedChildId: nil
        )
        return Session(
            id: "showcase-session-coffee",
            title: isEnglish ? "Pour-Over Guide" : "手冲咖啡比例",
            createdAt: now.addingTimeInterval(-120),
            updatedAt: now,
            messages: [.user(user), .assistant(reply)],
            rootMessageId: uId
        )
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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
            model: "deepseek-flash",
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

/// Real WKWebView + Mermaid + KaTeX + Export security verification harness used by XCUITest (`-previewWebSecurityPort`).
struct WebSecurityAuditView: View {
    let port: Int

    @State private var controlLoaded = false
    @State private var streamAttackCode = "flowchart LR\n  A[\"stream\" --> "
    @State private var isStreamingAttack = true
    @State private var showFullscreenAttack = false
    @State private var flowchartOK = false
    @State private var sequenceOK = false
    @State private var fallbackOK = false
    @State private var katexOK = false
    @State private var exportHTML = ""
    @State private var exportWebViewLoaded = false
    @State private var auditStatus = "RUNNING"

    private var base: String { "http://127.0.0.1:\(port)" }

    private var attackImgSlash: String {
        "flowchart LR\n  A[\"x<img/src=\(base)/img-slash.png>\"] --> B[\"ok\"]"
    }

    private var attackImgNode: String {
        "flowchart LR\n  ImgNode@{ img: \"\(base)/img-node.png\", label: \"Icon\" } --> B[\"ok\"]"
    }

    private var attackThemeCSS: String {
        "%%{init: {'themeCSS': '.node rect { background-image: url(\(base)/theme-css.png); }'}}%%\nflowchart LR\n  T[\"Theme\"] --> U[\"Check\"]"
    }

    private var attackInlineBg: String {
        "flowchart LR\n  S[\"<div style='background-image:url(\(base)/inline-bg.png)'>bg</div>\"] --> E[\"Out\"]"
    }

    private var attackAtImport: String {
        "%%{init: {'themeCSS': '@import url(\"\(base)/at-import.css\");'}}%%\nflowchart LR\n  I[\"Import\"] --> J[\"Next\"]"
    }

    private var combinedFullscreenAttack: String {
        """
        %%{init: {'themeCSS': '@import url("\(base)/fullscreen-import.css"); .node rect { background-image: url(\(base)/fullscreen-theme.png); }'}}%%
        flowchart LR
          A["<img/src=\(base)/fullscreen-img.png>"] --> B["<div style='background-image:url(\(base)/fullscreen-bg.png)'>x</div>"]
          N@{ img: "\(base)/fullscreen-node.png", label: "Icon" } --> B
        """
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(auditStatus)
                    .font(.headline)
                    .accessibilityIdentifier("webSecurityAudit.result")

                // Broken diagram source fallback right near the top so accessibility always sees it onscreen
                MermaidDiagramView(
                    code: "flowchart LR\n  broken %%% invalid {{{",
                    isStreaming: false,
                    onDebugRenderState: { _, valid, didFail in
                        if !valid && didFail { fallbackOK = true }
                    }
                )

                UnprotectedControlWebView(url: "\(base)/control-probe.png") { ok in
                    controlLoaded = ok
                }
                .frame(height: 24)

                if !exportHTML.isEmpty {
                    AuditHTMLProbeWebView(html: exportHTML) {
                        exportWebViewLoaded = true
                    }
                    .frame(height: 24)
                }

                // Attack vectors under inline & streaming CSP
                MermaidDiagramView(code: streamAttackCode, isStreaming: isStreamingAttack)
                MermaidDiagramView(code: attackImgSlash, isStreaming: false)
                MermaidDiagramView(code: attackImgNode, isStreaming: false)
                MermaidDiagramView(code: attackThemeCSS, isStreaming: false)
                MermaidDiagramView(code: attackInlineBg, isStreaming: false)
                MermaidDiagramView(code: attackAtImport, isStreaming: false)

                // Benign diagrams verification
                MermaidDiagramView(
                    code: "flowchart LR\n  Start --> Middle --> Finish",
                    isStreaming: false,
                    onDebugRenderState: { height, valid, didFail in
                        if valid && !didFail && (height ?? 0) > 10 { flowchartOK = true }
                    }
                )
                MermaidDiagramView(
                    code: "sequenceDiagram\n  Alice->>Bob: Hi\n  Bob-->>Alice: Hello",
                    isStreaming: false,
                    onDebugRenderState: { height, valid, didFail in
                        if valid && !didFail && (height ?? 0) > 10 { sequenceOK = true }
                    }
                )
            }
            .padding()
        }
        .sheet(isPresented: $showFullscreenAttack) {
            MermaidFullScreenSheet(code: combinedFullscreenAttack)
        }
        .task {
            // 1. Stream an attack diagram from partial -> complete
            try? await Task.sleep(for: .milliseconds(350))
            streamAttackCode = attackImgSlash
            try? await Task.sleep(for: .milliseconds(350))
            isStreamingAttack = false

            // 2. Render fullscreen Mermaid with all attack vectors
            showFullscreenAttack = true
            try? await Task.sleep(for: .seconds(1.8))
            showFullscreenAttack = false

            // 3. Verify KaTeX rendering + bundled font loading under strict CSP
            let mathKey = MathRenderKey(
                latex: "\\Delta y = \\frac{\\lambda L}{d}",
                displayMode: true,
                fontSize: 19,
                isDark: false
            )
            let snap = await MathSnapshotStore.shared.renderSnapshot(for: mathKey)
            let fonts = await MathSnapshotStore.shared.verifyFontsLoaded()
            katexOK = (snap != nil && (snap?.size.width ?? 0) > 10
                && fonts.contains("KaTeX_Main") && fonts.contains("KaTeX_Math"))

            // 4. Verify PDF & editorial HTML export with attack Markdown emits 0 requests and no unescaped tags
            var u = UserMessage(id: "aud-u", content: "audit", files: [], createdAt: Date(), parentId: nil, selectedChildId: "aud-a")
            let attackMarkdown = """
            ![md-img](\(base)/export-md-img.png)

            <img/src=\(base)/export-raw-img.png>

            ```mermaid
            \(combinedFullscreenAttack)
            ```
            """
            let a = AssistantMessage(
                id: "aud-a",
                createdAt: Date(),
                model: "deepseek-flash",
                thinking: false,
                search: false,
                prefix: true,
                status: .done,
                blocks: [.text(TextPart(text: attackMarkdown))],
                stopReason: .endTurn,
                parentId: u.id,
                selectedChildId: nil
            )
            u.selectedChildId = a.id
            let session = Session(id: "aud-s", title: "Audit", createdAt: Date(), updatedAt: Date(),
                                  messages: [.user(u), .assistant(a)], rootMessageId: u.id)
            let html = ConversationExportBuilder.editorialHTML(for: session, locale: .enUS) ?? ""
            let pdfURL = try? ConversationPDFExporter.writePDFFile(for: session, locale: .enUS)
            let pdfExists = pdfURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            if let pdfURL { try? FileManager.default.removeItem(at: pdfURL.deletingLastPathComponent()) }
            let htmlSafe = !html.isEmpty && !html.lowercased().contains("<img")
            if htmlSafe {
                exportHTML = html
            }

            // Wait briefly for inline diagrams + export WKWebView settle
            for _ in 0..<25 {
                if controlLoaded && flowchartOK && sequenceOK && fallbackOK && katexOK && (!htmlSafe || exportWebViewLoaded) {
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            let exportOK = htmlSafe && pdfExists && exportWebViewLoaded
            auditStatus = "DONE|control=\(controlLoaded ? 1 : 0)|flowchart=\(flowchartOK ? 1 : 0)|sequence=\(sequenceOK ? 1 : 0)|fallback=\(fallbackOK ? 1 : 0)|katex=\(katexOK ? 1 : 0)|export=\(exportOK ? 1 : 0)"
        }
    }
}

private struct UnprotectedControlWebView: UIViewRepresentable {
    let url: String
    let onComplete: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onComplete: onComplete) }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = context.coordinator
        let html = "<!doctype html><html><body><img id='p' src='\(url)'></body></html>"
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onComplete: (Bool) -> Void
        init(onComplete: @escaping (Bool) -> Void) { self.onComplete = onComplete }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                let loaded = (try? await webView.callAsyncJavaScript(
                    "const img = document.getElementById('p'); return Boolean(img && img.complete && img.naturalWidth > 0);",
                    arguments: [:],
                    in: nil,
                    contentWorld: .page
                ) as? Bool) ?? false
                onComplete(loaded)
            }
        }
    }
}

private struct AuditHTMLProbeWebView: UIViewRepresentable {
    let html: String
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onFinish: onFinish) }

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        view.navigationDelegate = context.coordinator
        view.loadHTMLString(html, baseURL: nil)
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        let onFinish: () -> Void
        init(onFinish: @escaping () -> Void) { self.onFinish = onFinish }
        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in onFinish() }
        }
    }
}
#endif
