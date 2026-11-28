#if DEBUG
import Foundation
import SwiftUI
/// Showcase conversations used by `-previewShowcase` screenshots.
extension PreviewFixtures {
    static func showcaseWeekendTripSession(now: Date, locale: AppLocale) -> Session {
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

    static func showcaseWavePhysicsSession(now: Date, locale: AppLocale) -> Session {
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

    static func showcaseCodeReviewSession(now: Date, locale: AppLocale) -> Session {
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

    static func showcaseSkyBlueSession(now: Date, locale: AppLocale) -> Session {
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

    static func showcaseCoffeeSession(now: Date, locale: AppLocale) -> Session {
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
}
#endif
