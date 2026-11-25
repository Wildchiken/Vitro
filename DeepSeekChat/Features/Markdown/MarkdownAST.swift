import Foundation

// Markdown syntax tree (Foundation only, so the parser can be unit-tested with plain `swiftc`).
//
// Block parsing keeps leaf text raw (`paragraph`, `heading`, table cells); inline parsing happens
// lazily at render time through `MarkdownInlineCache`, so while a reply streams only the blocks whose
// source changed are re-parsed.

enum MarkdownTableAlignment: Hashable, Sendable {
    case none, left, center, right
}

struct MarkdownTable: Hashable, Sendable {
    var alignments: [MarkdownTableAlignment]
    /// Raw inline source of the header cells.
    var header: [String]
    /// Raw inline source of the body cells; rows are padded / truncated to the header width.
    var rows: [[String]]
}

struct MarkdownListItem: Hashable, Sendable {
    /// GFM task list state; `nil` for a normal item.
    var checked: Bool?
    var blocks: [MarkdownBlock]
}

indirect enum MarkdownBlock: Hashable, Sendable {
    /// Raw inline source (lines joined with `\n`).
    case paragraph(String)
    case heading(level: Int, text: String)
    /// Fenced code. `closed == false` while the closing fence has not arrived yet (streaming).
    case code(language: String, code: String, closed: Bool)
    /// Display math (`$$ … $$` or `\[ … \]`).
    case math(String, closed: Bool)
    case quote([MarkdownBlock])
    case list(ordered: Bool, start: Int, items: [MarkdownListItem])
    case table(MarkdownTable)
    case thematicBreak

    var kind: Kind {
        switch self {
        case .paragraph: .paragraph
        case let .heading(level, _): level <= 3 ? .majorHeading : .minorHeading
        case .code: .code
        case .math: .math
        case .quote: .quote
        case .list: .list
        case .table: .table
        case .thematicBreak: .rule
        }
    }

    enum Kind: Hashable, Sendable {
        case paragraph, majorHeading, minorHeading, code, math, quote, list, table, rule
    }
}

indirect enum MarkdownInline: Hashable, Sendable {
    case text(String)
    /// Soft line break — DeepSeek renders every source newline as a visual line break.
    case softBreak
    case hardBreak
    case code(String)
    case emphasis([MarkdownInline])
    case strong([MarkdownInline])
    case strikethrough([MarkdownInline])
    /// `url` is the raw destination; the renderer sanitizes it.
    case link(url: String, title: String?, children: [MarkdownInline])
    case image(url: String, alt: String)
    case math(String)
    /// `[citation:N]` marker, `N` = `Source.index`.
    case citation(Int)
}

extension MarkdownInline {
    /// Plain text of the node (used for image alt text and accessibility).
    var plainText: String {
        switch self {
        case let .text(text): text
        case .softBreak, .hardBreak: "\n"
        case let .code(code): code
        case let .emphasis(children), let .strong(children), let .strikethrough(children):
            children.map(\.plainText).joined()
        case let .link(_, _, children): children.map(\.plainText).joined()
        case let .image(_, alt): alt
        case let .math(tex): tex
        case .citation: ""
        }
    }

    var containsImage: Bool {
        switch self {
        case .image: true
        case let .emphasis(children), let .strong(children), let .strikethrough(children),
             let .link(_, _, children):
            children.contains { $0.containsImage }
        default: false
        }
    }
}

// MARK: - Remote Image Loading Policy & Tap-to-Load Controller

enum RemoteImagePolicy {
    /// Only `https://` URLs with a non-empty host are allowed for remote Markdown images.
    static func validatedHTTPSURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Hostname (lowercased) or fallback scheme/text shown in the placeholder card.
    static func displayHost(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed) {
            if let host = url.host?.lowercased(), !host.isEmpty {
                return host
            }
            if let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
                return scheme
            }
        }
        return trimmed
    }
}

/// Blocks HTTP redirects to non-HTTPS URLs (e.g. HTTPS -> HTTP downgrades).
final class HTTPSOnlyRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let url = request.url,
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host,
              !host.isEmpty else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

enum RemoteImageLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded(Data)
    case failed
    case blockedNonHTTPS
}

/// Explicit tap-only image fetcher enforcing HTTPS-only URLs and redirects.
final class RemoteImageLoader: @unchecked Sendable {
    static let shared = RemoteImageLoader()
    static let debugRequestRecordedNotification = Notification.Name("Vitro.RemoteImageRequestRecorded")

    private let session: URLSession
    private let redirectDelegate: HTTPSOnlyRedirectDelegate
    private let maxBytes: Int
    private let lock = NSLock()
    private var requestCount = 0
    private var recordedURLs: [URL] = []

    init(session: URLSession? = nil, maxBytes: Int = 10 * 1024 * 1024) {
        let delegate = HTTPSOnlyRedirectDelegate()
        self.redirectDelegate = delegate
        self.maxBytes = maxBytes
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }
    }

    var debugRequestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requestCount
    }

    var debugRequestedURLs: [URL] {
        lock.lock()
        defer { lock.unlock() }
        return recordedURLs
    }

    func resetDebugStats() {
        lock.withLock {
            requestCount = 0
            recordedURLs.removeAll()
        }
    }

    private func recordRequest(_ url: URL) {
        lock.withLock {
            requestCount += 1
            if recordedURLs.count >= 64 {
                recordedURLs.removeFirst(recordedURLs.count - 63)
            }
            recordedURLs.append(url)
        }
    }

    func load(urlString: String) async -> RemoteImageLoadState {
        guard let url = RemoteImagePolicy.validatedHTTPSURL(urlString) else {
            return .blockedNonHTTPS
        }

        recordRequest(url)
        NotificationCenter.default.post(name: Self.debugRequestRecordedNotification, object: nil)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("image/*", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
            guard !Task.isCancelled else { return .idle }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                return .failed
            }
            if let finalScheme = response.url?.scheme?.lowercased(), finalScheme != "https" {
                return .blockedNonHTTPS
            }
            guard !data.isEmpty, data.count <= maxBytes else {
                return .failed
            }
            return .loaded(data)
        } catch {
            return Task.isCancelled ? .idle : .failed
        }
    }
}
