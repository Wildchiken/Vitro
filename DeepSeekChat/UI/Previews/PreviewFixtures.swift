#if DEBUG
import Foundation
import SwiftUI
import WebKit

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
#endif
