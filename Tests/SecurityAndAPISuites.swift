import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Final Pre-Release Security & Search Snippet Suites

final class MockRecordingURLProtocol: URLProtocol, @unchecked Sendable {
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

func makeInterceptedSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [MockRecordingURLProtocol.self]
    config.timeoutIntervalForRequest = 5
    return URLSession(configuration: config)
}

@MainActor
func testRemoteMarkdownImagePolicyLoaderAndPDFExport() async throws {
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

func testSameHostFaviconPolicyAndRedirectBlocking() async throws {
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

func testWebRenderCSPPolicy() throws {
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

func testSearchSnippetsStripMarkdownAndChineseSummarySpacing() throws {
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

    // The list preview reads only the start of a long reply, and looks further when the start yields too little.
    var question = makeUser(id: "pv-u", content: "长回复")
    question.selectedChildId = "pv-a"
    func preview(of reply: String) -> String? {
        let answer = makeAssistant(id: "pv-a", text: reply, parentId: "pv-u")
        return Session(id: "pv", title: "t", createdAt: Date(), updatedAt: Date(),
                       messages: [.user(question), .assistant(answer)], rootMessageId: "pv-u").computeLastPreview()
    }
    let longReply = "开头结论。\n\n" + String(repeating: "很长的正文。", count: 2_000)
    try checkEqual(preview(of: longReply), preview(of: String(longReply.prefix(1_000))))
    let lateText = String(repeating: "---\n", count: 600) + "后面才有字。"
    try checkEqual(preview(of: lateText), "后面才有字。")

    // 4. A code language is dropped by cleaning; the fallback still shows no fences or bold markers.
    let languageSnippet = SessionSearchIndex.makeSnippet(from: "## 实现\n\n```python\nprint(1)\n```\n\n**结束**。", terms: ["python"])
    try check(languageSnippet.contains("python"), "The searched language must stay highlightable: '\(languageSnippet)'")
    try check(!languageSnippet.contains("```") && !languageSnippet.contains("**") && !languageSnippet.contains("##"),
              "A search snippet shows no Markdown markers: '\(languageSnippet)'")
}

// MARK: - Suite 35: MessageUsage output_tokens_details.safety_tokens Decoding

func testModelLineupAndThinkingEffortEncoding() throws {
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

func testMessageUsageSafetyTokensDecoding() throws {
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
