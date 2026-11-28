import Foundation

// Derives UI structure from reply blocks (port of chat-demo `services/chat/view.ts`):
// the thinking/tool step timeline, the answer markdown with citation markers, and citable sources.
// Pure computation — never mutates blocks (they are sent back verbatim).

struct Source: Hashable, Identifiable, Sendable {
    var url: String
    var title: String
    /// Server site name, falling back to the host without `www.`.
    var siteName: String
    /// RFC 3339 for search results; raw crawler date for read links.
    var publishedAt: String?
    var snippet: String?
    var siteIcon: String?
    /// Citation badge / result list number, starting at 1.
    var index: Int

    var id: String { url }
}

enum ToolStatus: Hashable, Sendable { case wip, done, failed }

struct SearchStep: Hashable, Sendable {
    /// ID of the first call in this step.
    var key: String
    var kind: ServerToolKind
    var queries: [String]
    var results: [Source]
    var status: ToolStatus
}

struct PageItem: Hashable, Sendable, Identifiable {
    var id: String
    var url: String
    var title: String
    var status: ToolStatus
}

struct FindPattern: Hashable, Sendable, Identifiable {
    var id: String
    var pattern: String
    var status: ToolStatus
}

enum ReplyStep: Hashable, Sendable, Identifiable {
    case search(SearchStep)
    case open(key: String, pages: [PageItem])
    case find(key: String, patterns: [FindPattern])
    case readLink(key: String, links: [PageItem])
    case thinking(key: String, blocks: [ThinkingPart])
    /// Text emitted before a tool call.
    case preamble(key: String, markdown: String)

    var id: String {
        switch self {
        case let .search(step): "search-\(step.key)"
        case let .open(key, _): "open-\(key)"
        case let .find(key, _): "find-\(key)"
        case let .readLink(key, _): "read-\(key)"
        case let .thinking(key, _): key
        case let .preamble(key, _): key
        }
    }
}

struct ReplyLayout: Hashable, Sendable {
    var steps: [ReplyStep]
    /// Text after the last thinking/tool block; `markdown` has `[citation:N]` markers inserted.
    var answer: (markdown: String, text: String)?
    /// Every source the answer citations may point to, ordered by index.
    var sources: [Source]
    /// De-duplicated search results, for the bottom summary and the results sheet.
    var searchResults: [Source]

    static func == (lhs: ReplyLayout, rhs: ReplyLayout) -> Bool {
        lhs.steps == rhs.steps && lhs.answer?.markdown == rhs.answer?.markdown
            && lhs.sources == rhs.sources && lhs.searchResults == rhs.searchResults
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(steps)
        hasher.combine(answer?.markdown)
    }
}

enum ReplyLayoutBuilder {
    static func siteName(_ url: String) -> String {
        guard let host = URL(string: url)?.host() else { return "" }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func status(_ result: ReplyBlock?, streaming: Bool) -> ToolStatus {
        switch result {
        case let .webSearchToolResult(block): block.hasError ? .failed : .done
        case let .webFetchToolResult(block): block.content.result != nil ? .done : .failed
        default: streaming ? .wip : .failed
        }
    }

    private static func merge(_ statuses: [ToolStatus]) -> ToolStatus {
        if statuses.contains(.wip) { return .wip }
        return statuses.allSatisfy { $0 == .failed } ? .failed : .done
    }

    /// Source registry: each URL is numbered once, in order of first appearance.
    private final class Registry {
        var list: [Source] = []
        var byURL: [String: Int] = [:]

        @discardableResult
        func add(url: String, title: String?, publishedAt: String?, result: WebSearchResult? = nil) -> Source {
            let site = result?.siteName?.trimmingCharacters(in: .whitespaces).nonEmpty ?? ReplyLayoutBuilder.siteName(url)
            let snippet = result?.snippet?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty
            let icon = result?.siteIcon?.trimmingCharacters(in: .whitespaces).nonEmpty
            if let index = byURL[url] {
                var existing = list[index]
                // A page may be opened first or arrive with partial metadata; fill gaps later.
                if existing.title == url, let title, !title.isEmpty { existing.title = title }
                if existing.siteName == ReplyLayoutBuilder.siteName(url) { existing.siteName = site }
                if existing.publishedAt == nil { existing.publishedAt = publishedAt }
                if existing.snippet == nil { existing.snippet = snippet }
                if existing.siteIcon == nil { existing.siteIcon = icon }
                list[index] = existing
                return existing
            }
            let source = Source(url: url, title: (title?.isEmpty == false ? title! : url), siteName: site,
                                publishedAt: publishedAt, snippet: snippet, siteIcon: icon, index: list.count + 1)
            byURL[url] = list.count
            list.append(source)
            return source
        }

        func current(_ url: String) -> Source? { byURL[url].map { list[$0] } }
    }

    private struct PendingText {
        var index: Int
        var text: String
        var citations: [TextCitation]?
    }

    /// Joins text blocks into one markdown string. The server starts a new block after a cited one,
    /// so the citation position is the end of the block — inserted before trailing whitespace.
    private static func join(_ blocks: [PendingText], registry: Registry) -> (markdown: String, text: String) {
        var markdown = ""
        var text = ""
        for block in blocks {
            text += block.text
            var indexes: [Int] = []
            for citation in block.citations ?? [] {
                let index = registry.add(url: citation.url, title: citation.title, publishedAt: nil).index
                if !indexes.contains(index) { indexes.append(index) }
            }
            if indexes.isEmpty {
                markdown += block.text
            } else {
                var bodyEnd = block.text.endIndex
                while bodyEnd > block.text.startIndex,
                      block.text[block.text.index(before: bodyEnd)].isWhitespace {
                    bodyEnd = block.text.index(before: bodyEnd)
                }
                markdown += block.text[..<bodyEnd]
                for index in indexes { markdown += "[citation:\(index)]" }
                markdown += block.text[bodyEnd...]
            }
        }
        return (markdown, text)
    }

    static func build(_ reply: AssistantMessage, streaming: Bool) -> ReplyLayout {
        var results: [String: ReplyBlock] = [:]
        for block in reply.blocks {
            switch block {
            case let .webSearchToolResult(r): results[r.toolUseId] = block
            case let .webFetchToolResult(r): results[r.toolUseId] = block
            default: break
            }
        }

        let registry = Registry()
        var searchResultURLs: [String] = []

        // Sources are numbered by order of search results / opened pages, independent of citations.
        for block in reply.blocks {
            guard case let .serverToolUse(use) = block else { continue }
            switch results[use.id] {
            case let .webSearchToolResult(r):
                for item in r.results {
                    let source = registry.add(url: item.url, title: item.title, publishedAt: item.pageAge, result: item)
                    if !searchResultURLs.contains(source.url) { searchResultURLs.append(source.url) }
                }
            case let .webFetchToolResult(r):
                if use.kind == .deepSearch, let fetched = r.content.result {
                    registry.add(url: fetched.url, title: fetched.content.title, publishedAt: fetched.publishedAt)
                }
            default: break
            }
        }

        var steps: [ReplyStep] = []
        var pendingText: [PendingText] = []
        var thinkingStepIndex: Int?
        /// Index into `steps` of the merged plain search step per kind.
        var mergedSearch: [ServerToolKind: Int] = [:]

        func flushPreamble() {
            guard !pendingText.isEmpty else { return }
            let (markdown, _) = join(pendingText, registry: registry)
            if !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                steps.append(.preamble(key: "text-\(pendingText[0].index)", markdown: markdown))
            }
            pendingText = []
        }

        for (index, block) in reply.blocks.enumerated() {
            // Templates are shown by `ReplyNotice`, never mixed into the answer or preambles.
            if block.isTemplate { continue }
            if case .thinking = block {} else { thinkingStepIndex = nil }

            switch block {
            case let .text(part):
                pendingText.append(PendingText(index: index, text: part.text, citations: part.citations))

            case let .thinking(part):
                // Adjacent thinking blocks share one dot and markdown body.
                if let i = thinkingStepIndex, case let .thinking(key, blocks) = steps[i] {
                    steps[i] = .thinking(key: key, blocks: blocks + [part])
                } else if !part.thinking.isEmpty {
                    flushPreamble()
                    steps.append(.thinking(key: "thinking-\(index)", blocks: [part]))
                    thinkingStepIndex = steps.count - 1
                }

            case let .serverToolUse(use):
                let result = results[use.id]
                let fetched: WebFetchResult? = if case let .webFetchToolResult(r) = result { r.content.result } else { nil }
                // A read_link with only a signature and no plain URL is used for requests but not displayed.
                if case let .readLink(url) = use.input, url.isEmpty, (fetched?.url ?? "").isEmpty { continue }
                flushPreamble()
                let status = status(result, streaming: streaming)

                switch use.input {
                case let .search(_, queries):
                    var found: [Source] = []
                    if case let .webSearchToolResult(r) = result {
                        for item in r.results {
                            found.append(registry.add(url: item.url, title: item.title, publishedAt: item.pageAge, result: item))
                        }
                    }
                    // Plain search merges per kind at the first position; deep search merges only adjacent calls.
                    var targetIndex: Int?
                    if use.kind.isDeepSearch {
                        if case let .search(last)? = steps.last, last.kind == use.kind { targetIndex = steps.count - 1 }
                    } else {
                        targetIndex = mergedSearch[use.kind]
                    }
                    if let i = targetIndex, case var .search(step) = steps[i] {
                        step.queries += queries
                        for source in found where !step.results.contains(where: { $0.url == source.url }) {
                            step.results.append(source)
                        }
                        step.status = merge([step.status, status])
                        steps[i] = .search(step)
                    } else {
                        steps.append(.search(SearchStep(key: use.id, kind: use.kind, queries: queries, results: found, status: status)))
                        if !use.kind.isDeepSearch { mergedSearch[use.kind] = steps.count - 1 }
                    }

                case let .readLink(url):
                    // Read-link shows only while in progress; hidden afterwards (results still kept for requests).
                    guard status == .wip else { continue }
                    let page = PageItem(id: use.id, url: url.isEmpty ? (fetched?.url ?? "") : url,
                                        title: fetched?.content.title?.nonEmpty ?? url, status: status)
                    if case let .readLink(key, links)? = steps.last {
                        steps[steps.count - 1] = .readLink(key: key, links: links + [page])
                    } else {
                        steps.append(.readLink(key: use.id, links: [page]))
                    }

                case let .openPage(url):
                    let page = PageItem(id: use.id, url: url.isEmpty ? (fetched?.url ?? "") : url,
                                        title: fetched?.content.title?.nonEmpty ?? url, status: status)
                    if case let .open(key, pages)? = steps.last {
                        steps[steps.count - 1] = .open(key: key, pages: pages + [page])
                    } else {
                        steps.append(.open(key: use.id, pages: [page]))
                    }

                case let .findInPage(_, pattern):
                    let item = FindPattern(id: use.id, pattern: pattern, status: status)
                    if case let .find(key, patterns)? = steps.last {
                        steps[steps.count - 1] = .find(key: key, patterns: patterns + [item])
                    } else {
                        steps.append(.find(key: use.id, patterns: [item]))
                    }
                }

            case .webSearchToolResult, .webFetchToolResult:
                continue
            }
        }

        var answer: (markdown: String, text: String)?
        if !pendingText.isEmpty {
            let joined = join(pendingText, registry: registry)
            if !joined.text.isEmpty { answer = joined }
        }
        // Re-resolve steps' sources so late metadata updates are reflected.
        steps = steps.map { step in
            guard case var .search(s) = step else { return step }
            s.results = s.results.map { registry.current($0.url) ?? $0 }
            return .search(s)
        }
        return ReplyLayout(
            steps: steps,
            answer: answer,
            sources: registry.list,
            searchResults: searchResultURLs.compactMap { registry.current($0) }
        )
    }

    /// Total thinking time in seconds (≥ 1); nil when no thinking block has timing.
    static func totalThinkingSeconds(_ steps: [ReplyStep], now: Date) -> Int? {
        var total: TimeInterval = 0
        var hasTiming = false
        for step in steps {
            guard case let .thinking(_, blocks) = step else { continue }
            for block in blocks {
                if let elapsed = block.elapsedSeconds {
                    total += elapsed
                    hasTiming = true
                    continue
                }
                guard let started = block.startedAt else { return nil }
                total += (block.endedAt ?? now).timeIntervalSince(started)
                hasTiming = true
            }
        }
        return hasTiming ? max(1, Int(total.rounded())) : nil
    }

    /// Title of the collapsible thinking area.
    @MainActor
    static func areaTitle(_ layout: ReplyLayout, streaming: Bool, now: Date, hasResponse: Bool) -> String {
        if hasResponse {
            guard let count = totalThinkingSeconds(layout.steps, now: now) else { return tr("thinkingSwitch") }
            return tr(count == 1 ? "messageThinkDuration" : "messageThinkDurationPlural", ["count": String(count)])
        }
        if !streaming { return tr("messageThinkStopped") }
        switch layout.steps.last {
        case let .search(step) where step.status == .wip:
            return tr(step.kind.isImageSearch ? "imageSearching" : "deepSearchSearching")
        case let .open(_, pages) where pages.contains { $0.status == .wip }:
            return tr("groupTitleToolOpen")
        case let .find(_, patterns) where patterns.contains { $0.status == .wip }:
            return tr("groupTitleToolOpen")
        case let .readLink(_, links) where links.contains { $0.status == .wip }:
            return tr("readingLink")
        default:
            return tr("messageThinking")
        }
    }
}

extension String {
    /// nil when empty.
    var nonEmpty: String? { isEmpty ? nil : self }
}

// MARK: - Favicon Same-Host Policy

enum FaviconPolicy {
    struct Resolution: Equatable, Sendable {
        var url: URL
        var expectedHost: String
        var allowHTTP: Bool
    }

    static func normalizedHost(of url: URL) -> String? {
        guard var host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return nil
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        return host.isEmpty ? nil : host
    }

    /// Resolves the icon URL for a search/citation source.
    /// Only accepts `siteIcon` when it matches the source webpage's exact host (and does not downgrade HTTPS -> HTTP);
    /// otherwise ignores `siteIcon` and falls back to `<sourceHost>/favicon.ico`.
    static func resolve(for source: Source) -> Resolution? {
        guard let pageURL = URL(string: source.url.trimmingCharacters(in: .whitespacesAndNewlines)),
              let pageScheme = pageURL.scheme?.lowercased(),
              pageScheme == "http" || pageScheme == "https",
              let pageHost = normalizedHost(of: pageURL) else {
            return nil
        }

        if let rawIcon = source.siteIcon?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawIcon.isEmpty,
           let iconURL = URL(string: rawIcon),
           let iconScheme = iconURL.scheme?.lowercased(),
           iconScheme == "http" || iconScheme == "https",
           normalizedHost(of: iconURL) == pageHost,
           !(pageScheme == "https" && iconScheme == "http") {
            return Resolution(url: iconURL, expectedHost: pageHost, allowHTTP: iconScheme == "http")
        }

        var components = URLComponents()
        components.scheme = (pageScheme == "http") ? "http" : "https"
        components.host = pageHost
        components.port = pageURL.port
        components.path = "/favicon.ico"
        guard let fallbackURL = components.url else { return nil }
        return Resolution(url: fallbackURL, expectedHost: pageHost, allowHTTP: pageScheme == "http")
    }

    static func faviconURL(for source: Source) -> (url: URL, expectedHost: String)? {
        guard let resolution = resolve(for: source) else { return nil }
        return (resolution.url, resolution.expectedHost)
    }

    static func shouldFollowRedirect(expectedHost: String, allowHTTP: Bool, to request: URLRequest) -> Bool {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              let host = normalizedHost(of: url),
              host == expectedHost else {
            return false
        }
        if scheme == "https" { return true }
        return allowHTTP && scheme == "http"
    }

    static func makeSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        return config
    }
}

/// Blocks cross-host HTTP redirects and HTTPS -> HTTP downgrades when fetching favicons.
final class SameHostRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let expectedHost: String
    let allowHTTP: Bool

    init(expectedHost: String, allowHTTP: Bool = false) {
        self.expectedHost = expectedHost.lowercased()
        self.allowHTTP = allowHTTP
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        if FaviconPolicy.shouldFollowRedirect(expectedHost: expectedHost, allowHTTP: allowHTTP, to: request) {
            completionHandler(request)
        } else {
            completionHandler(nil)
        }
    }
}
