#if DEBUG
import Foundation
import SwiftUI
/// Sample sessions covering rich markdown, errors, legacy thinking and interrupted replies.
extension PreviewFixtures {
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
}
#endif
