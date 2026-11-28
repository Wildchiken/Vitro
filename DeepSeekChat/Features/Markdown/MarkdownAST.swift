import CoreGraphics
import Foundation
import ImageIO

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

    /// Only `https://` URLs with a non-empty host are allowed for remote Markdown images.
    static func validatedHTTPSURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              normalizedHost(of: url) != nil else {
            return nil
        }
        return url
    }

    /// Hostname (lowercased) or fallback scheme/text shown in the placeholder card.
    static func displayHost(for raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed) {
            if let host = normalizedHost(of: url) {
                return host
            }
            if let scheme = url.scheme?.lowercased(), !scheme.isEmpty {
                return scheme
            }
        }
        return trimmed
    }
}

/// Off-main-thread ImageIO downsampler so large remote photos never decode full raw dimensions into memory.
enum RemoteImageDecoder {
    static func downsampleCGImage(data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

enum RemoteImageLoadState: Equatable, Sendable {
    case idle
    case loading
    case loaded(Data)
    case redirected(targetURL: URL, targetHost: String)
    case tooLarge
    case failed
    case blockedNonHTTPS
}

/// Streaming per-task delegate that blocks cross-host redirects and aborts immediately when exceeding `maxBytes`.
private final class StreamingRemoteImageDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let expectedHost: String
    private let maxBytes: Int
    private let lock = NSLock()
    private var continuation: CheckedContinuation<RemoteImageLoadState, Never>?
    private var buffer = Data()
    private var redirectTarget: (url: URL, host: String)?
    private var blockedNonHTTPS = false
    private var exceededLimit = false
    private var httpFailed = false
    private var taskCancelled = false

    init(expectedHost: String, maxBytes: Int, continuation: CheckedContinuation<RemoteImageLoadState, Never>) {
        self.expectedHost = expectedHost
        self.maxBytes = maxBytes
        self.continuation = continuation
    }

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
              let newHost = RemoteImagePolicy.normalizedHost(of: url) else {
            lock.withLock { blockedNonHTTPS = true }
            completionHandler(nil)
            return
        }
        if newHost != expectedHost {
            lock.withLock { redirectTarget = (url, newHost) }
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        let abortDisposition: URLSession.ResponseDisposition? = lock.withLock {
            if redirectTarget != nil || blockedNonHTTPS {
                return .cancel
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                httpFailed = true
                return .cancel
            }
            if response.expectedContentLength > Int64(maxBytes) {
                exceededLimit = true
                return .cancel
            }
            return nil
        }
        completionHandler(abortDisposition ?? .allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let shouldCancel = lock.withLock { () -> Bool in
            if taskCancelled || exceededLimit || blockedNonHTTPS || httpFailed || redirectTarget != nil {
                return false
            }
            if buffer.count + data.count > maxBytes {
                exceededLimit = true
                taskCancelled = true
                buffer.removeAll(keepingCapacity: false)
                return true
            }
            buffer.append(data)
            return false
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let outcomeAndContinuation: (RemoteImageLoadState, CheckedContinuation<RemoteImageLoadState, Never>?) = lock.withLock {
            let cont = self.continuation
            self.continuation = nil

            if let redirectTarget {
                return (.redirected(targetURL: redirectTarget.url, targetHost: redirectTarget.host), cont)
            }
            if blockedNonHTTPS {
                return (.blockedNonHTTPS, cont)
            }
            if exceededLimit {
                return (.tooLarge, cont)
            }
            if httpFailed {
                return (.failed, cont)
            }
            if let nsErr = error as NSError?,
               nsErr.domain == NSURLErrorDomain,
               nsErr.code == NSURLErrorCancelled {
                return (.idle, cont)
            }
            if error != nil {
                return (.failed, cont)
            }
            if let finalURL = task.currentRequest?.url ?? task.originalRequest?.url,
               finalURL.scheme?.lowercased() != "https" {
                return (.blockedNonHTTPS, cont)
            }
            guard !buffer.isEmpty, buffer.count <= maxBytes else {
                return (.failed, cont)
            }
            return (.loaded(buffer), cont)
        }
        outcomeAndContinuation.1?.resume(returning: outcomeAndContinuation.0)
    }
}

/// Explicit tap-only image fetcher enforcing HTTPS-only, strict single-host connections, and streaming 10 MB limit.
final class RemoteImageLoader: @unchecked Sendable {
    static let shared = RemoteImageLoader()
    static let debugRequestRecordedNotification = Notification.Name("Vitro.RemoteImageRequestRecorded")

    private let session: URLSession
    private let maxBytes: Int
    private let lock = NSLock()
    private var requestCount = 0
    private var recordedURLs: [URL] = []

    init(session: URLSession? = nil, maxBytes: Int = 10 * 1024 * 1024) {
        self.maxBytes = maxBytes
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.httpShouldSetCookies = false
            config.httpCookieAcceptPolicy = .never
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 30
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: config)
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
        guard let url = RemoteImagePolicy.validatedHTTPSURL(urlString),
              let expectedHost = RemoteImagePolicy.normalizedHost(of: url) else {
            return .blockedNonHTTPS
        }

        recordRequest(url)
        NotificationCenter.default.post(name: Self.debugRequestRecordedNotification, object: nil)

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("image/*", forHTTPHeaderField: "Accept")

        let dataTask = session.dataTask(with: request)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let delegate = StreamingRemoteImageDelegate(
                    expectedHost: expectedHost,
                    maxBytes: maxBytes,
                    continuation: continuation
                )
                dataTask.delegate = delegate
                dataTask.resume()
            }
        } onCancel: {
            dataTask.cancel()
        }
    }
}

// MARK: - Offline WebKit Render Security Policy

enum WebRenderSecurity {
    static let scheme = "vitro-asset"
    static let host = "bundle"
    static let mermaidPageFilename = "mermaid.html"
    static let katexPageFilename = "katex.html"
    static let mermaidPageURL = URL(string: "\(scheme)://\(host)/\(mermaidPageFilename)")!
    static let katexPageURL = URL(string: "\(scheme)://\(host)/\(katexPageFilename)")!

    /// Strict CSP for Mermaid: blocks all network origins; permits only bundled scripts (`'self'`),
    /// inline script/style needed for local template + SVG themes, data:/blob: images, and bundled/data fonts.
    static let mermaidCSP =
        "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'unsafe-inline'; " +
        "img-src data: blob:; font-src 'self' data:; connect-src 'none'; media-src 'none'; " +
        "object-src 'none'; frame-src 'none'; worker-src 'none'; base-uri 'none'; form-action 'none';"

    /// Strict CSP for KaTeX: blocks all network origins; permits bundled CSS/JS/woff2 fonts (`'self'`),
    /// inline setup script/style, and data:/blob: images.
    static let katexCSP =
        "default-src 'none'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; " +
        "img-src data: blob:; font-src 'self' data:; connect-src 'none'; media-src 'none'; " +
        "object-src 'none'; frame-src 'none'; worker-src 'none'; base-uri 'none'; form-action 'none';"

    static func isAllowedBundleAsset(_ filename: String) -> Bool {
        guard !filename.isEmpty,
              !filename.contains("/"),
              !filename.contains("\\"),
              !filename.contains("..") else {
            return false
        }
        if filename == "mermaid.min.js" || filename == "katex.min.js" || filename == "katex.min.css" {
            return true
        }
        return filename.hasPrefix("KaTeX_") && filename.hasSuffix(".woff2")
    }
}
