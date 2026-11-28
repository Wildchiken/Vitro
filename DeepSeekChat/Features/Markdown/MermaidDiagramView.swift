import SwiftUI
import WebKit

/// Renders a Mermaid code block via bundled `mermaid.min.js` inside a transparent, auto-sized WKWebView
/// (port of chat-demo `MermaidDiagram.tsx` + `services/markdown/mermaid.ts`).
struct MermaidDiagramView: View {
    var code: String
    var isStreaming: Bool
#if DEBUG
    var onDebugRenderState: ((CGFloat?, Bool, Bool) -> Void)? = nil
#endif

    @Environment(\.colorScheme) private var colorScheme
    @State private var renderedHeight: CGFloat = 0
    @State private var hasDiagram = false
    @State private var failed = false

    private var isDark: Bool { colorScheme == .dark }
    private var trimmedEmpty: Bool { code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        ZStack {
            MermaidWebView(
                code: code,
                isStreaming: isStreaming,
                isDark: isDark,
                onStateChange: { height, valid, didFail in
                    if let height, height > 0 {
                        renderedHeight = height
                    }
                    hasDiagram = valid
                    failed = didFail
#if DEBUG
                    onDebugRenderState?(height, valid, didFail)
#endif
                }
            )
            .frame(height: (!isStreaming && failed) ? 0 : (hasDiagram ? max(renderedHeight, 40) : 160))
            .opacity(hasDiagram ? 1 : 0)
            .clipped()

            if !hasDiagram {
                if !isStreaming && failed {
                    sourceFallbackView
                } else {
                    statusOverlay
                        .frame(maxWidth: .infinity, minHeight: 160)
                }
            }
        }
        .padding(.vertical, (!hasDiagram && !isStreaming && failed) ? 0 : 8)
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if !isStreaming && trimmedEmpty {
            Text(tr("mermaidEmpty"))
                .font(.footnote)
                .foregroundStyle(Color.secondaryText)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(tr("mermaidLoading"))
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryText)
            }
        }
    }

    private var sourceFallbackView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DSSpacing.xs) {
                Image(systemName: "exclamationmark.triangle")
                    .font(DSFont.caption)
                    .foregroundStyle(Color.secondaryText)
                Text(tr("mermaidRenderFail"))
                    .font(DSFont.caption)
                    .foregroundStyle(Color.secondaryText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 13)
            .padding(.top, 10)
            .padding(.bottom, 6)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(MarkdownHighlighter.highlight(code, language: "mermaid", isDark: isDark))
                    .font(.system(.caption, design: .monospaced))
                    .lineSpacing(3.5)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("mermaid.sourceFallback")
            .excludesDrawerGesture(true)
        }
    }
}

/// Full-screen pinch-zoomable Mermaid diagram viewer.
struct MermaidFullScreenSheet: View {
    var code: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var hasDiagram = false
    @State private var failed = false

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        NavigationStack {
            ZStack {
                Color.chatBackground.ignoresSafeArea()
                MermaidWebView(
                    code: code,
                    isStreaming: false,
                    isDark: isDark,
                    zoomable: true,
                    onStateChange: { _, valid, didFail in
                        hasDiagram = valid
                        failed = didFail
                    }
                )
                .opacity(hasDiagram ? 1 : 0)

                if !hasDiagram {
                    if failed {
                        ScrollView {
                            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                                HStack(spacing: DSSpacing.xs) {
                                    Image(systemName: "exclamationmark.triangle")
                                        .foregroundStyle(Color.secondaryText)
                                    Text(tr("mermaidRenderFail"))
                                        .font(DSFont.meta)
                                        .foregroundStyle(Color.secondaryText)
                                }
                                .padding(.horizontal, DSSpacing.lg)
                                .padding(.top, DSSpacing.md)

                                ScrollView(.horizontal, showsIndicators: true) {
                                    Text(MarkdownHighlighter.highlight(code, language: "mermaid", isDark: isDark))
                                        .font(.system(.footnote, design: .monospaced))
                                        .lineSpacing(4)
                                        .textSelection(.enabled)
                                        .padding(DSSpacing.md)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .background(Color.codeBlockBackground, in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
                                .padding(.horizontal, DSSpacing.lg)
                                .accessibilityIdentifier("mermaid.sourceFallback")
                            }
                        }
                    } else {
                        ProgressView(tr("mermaidLoading"))
                    }
                }
            }
            .navigationTitle(tr("mermaidDiagram"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("done")) { dismiss() }
                }
            }
        }
    }
}

private struct MermaidWebView: UIViewRepresentable {
    var code: String
    var isStreaming: Bool
    var isDark: Bool
    var zoomable = false
    var onStateChange: (CGFloat?, Bool, Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(htmlTemplate: htmlTemplate(zoomable: zoomable), onStateChange: onStateChange)
    }

    func makeUIView(context: Context) -> WKWebView {
        let controller = WKUserContentController()
        let proxy = WeakScriptHandler(target: context.coordinator)
        controller.add(proxy, name: "mermaidBridge")

        let config = WKWebViewConfiguration()
        config.userContentController = controller
        config.websiteDataStore = .nonPersistent()
        config.setURLSchemeHandler(
            OfflineBundleSchemeHandler(
                pageFilename: WebRenderSecurity.mermaidPageFilename,
                html: context.coordinator.htmlTemplate,
                csp: WebRenderSecurity.mermaidCSP
            ),
            forURLScheme: WebRenderSecurity.scheme
        )

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: 160), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = zoomable
        webView.scrollView.contentInsetAdjustmentBehavior = zoomable ? .automatic : .never
        webView.scrollView.bounces = zoomable
        webView.scrollView.showsVerticalScrollIndicator = zoomable
        webView.scrollView.showsHorizontalScrollIndicator = zoomable
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator

        context.coordinator.webView = webView
        context.coordinator.scheduleUpdate(code: code, isStreaming: isStreaming, isDark: isDark)
        webView.load(URLRequest(url: WebRenderSecurity.mermaidPageURL))
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onStateChange = onStateChange
        context.coordinator.scheduleUpdate(code: code, isStreaming: isStreaming, isDark: isDark)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancel()
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "mermaidBridge")
    }

    private func htmlTemplate(zoomable: Bool) -> String {
        let viewport = zoomable
            ? "width=device-width, initial-scale=1.0, minimum-scale=0.5, maximum-scale=5.0, user-scalable=yes"
            : "width=device-width, initial-scale=1.0, maximum-scale=1.0"
        let bodyOverflow = zoomable ? "overflow: auto;" : "overflow-x: auto; overflow-y: hidden;"
        let diagramLayout = zoomable
            ? "min-height: 100vh; display: flex; align-items: center; justify-content: center; padding: 20px; box-sizing: border-box;"
            : "padding: 8px 14px; text-align: center;"
        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="\(viewport)">
          <meta http-equiv="Content-Security-Policy" content="\(WebRenderSecurity.mermaidCSP)">
          <script src="mermaid.min.js"></script>
          <style>
            html, body {
              margin: 0;
              padding: 0;
              background: transparent;
              \(bodyOverflow)
            }
            #diagram {
              \(diagramLayout)
            }
            #diagram svg {
              display: block;
              max-width: 100%;
              height: auto;
              margin: 0 auto;
            }
          </style>
        </head>
        <body>
          <div id="diagram"></div>
          <script>
            let renderCounter = 0;
            function sanitize(code) {
              return code.replace(/<((?:img|image)(?=[\\s/>]))/gi, '&lt;$1');
            }
            window.__renderMermaid = async function(code, dark, allowPrefix) {
              const container = document.getElementById('diagram');
              if (typeof mermaid === 'undefined') {
                window.webkit.messageHandlers.mermaidBridge.postMessage({ ok: false, fatal: true });
                return;
              }
              const trimmed = code.trim();
              if (!trimmed) {
                container.innerHTML = '';
                window.webkit.messageHandlers.mermaidBridge.postMessage({ ok: false, empty: true });
                return;
              }
              mermaid.initialize({
                theme: dark ? 'dark' : 'base',
                themeVariables: dark ? {
                  primaryColor: '#1F2D4D',
                  primaryBorderColor: '#5686FE',
                  primaryTextColor: '#F9FAFB',
                  lineColor: '#9CA3AF',
                  secondaryColor: '#222428',
                  tertiaryColor: '#1D1E22'
                } : {
                  primaryColor: '#EDF3FE',
                  primaryBorderColor: '#3964FE',
                  primaryTextColor: '#0F1115',
                  lineColor: '#5E6573',
                  secondaryColor: '#F3F5F8',
                  tertiaryColor: '#FFFFFF'
                },
                securityLevel: 'strict',
                startOnLoad: false,
                suppressErrorRendering: true
              });
              async function tryRender(src) {
                const id = 'mmd-' + (++renderCounter);
                const res = await mermaid.render(id, sanitize(src));
                return res.svg;
              }
              try {
                const svg = await tryRender(code);
                if (!svg || typeof svg !== 'string' || !svg.trim()) {
                  throw new Error('empty svg');
                }
                container.innerHTML = svg;
                const rect = container.getBoundingClientRect();
                if (!rect || rect.height <= 0) {
                  container.innerHTML = '';
                  throw new Error('zero height diagram');
                }
                window.webkit.messageHandlers.mermaidBridge.postMessage({
                  ok: true,
                  height: Math.ceil(rect.height),
                  code: code
                });
              } catch (e) {
                if (allowPrefix) {
                  const t = code.replace(/[\\s\\uFEFF\\xA0]+$/g, '');
                  const idx = Math.max(t.lastIndexOf('\\n'), t.lastIndexOf('\\r'));
                  const prefix = idx > 0 ? t.slice(0, idx) : '';
                  if (prefix) {
                    try {
                      const svg = await tryRender(prefix);
                      if (!svg || typeof svg !== 'string' || !svg.trim()) {
                        throw new Error('empty prefix svg');
                      }
                      container.innerHTML = svg;
                      const rect = container.getBoundingClientRect();
                      if (!rect || rect.height <= 0) {
                        container.innerHTML = '';
                        throw new Error('zero height prefix diagram');
                      }
                      window.webkit.messageHandlers.mermaidBridge.postMessage({
                        ok: true,
                        height: Math.ceil(rect.height),
                        code: prefix
                      });
                      return;
                    } catch (_) {}
                  }
                  window.webkit.messageHandlers.mermaidBridge.postMessage({ ok: false, streaming: true });
                } else {
                  container.innerHTML = '';
                  window.webkit.messageHandlers.mermaidBridge.postMessage({ ok: false, streaming: false });
                }
              }
            };
          </script>
        </body>
        </html>
        """
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let htmlTemplate: String
        var onStateChange: (CGFloat?, Bool, Bool) -> Void

        private var didAllowInitialLoad = false
        private var pageLoaded = false
        private var latestCode = ""
        private var latestStreaming = false
        private var latestDark = false
        private var lastRenderedKey = ""
        private var hasValidDiagram = false
        private var throttleTask: Task<Void, Never>?

        init(htmlTemplate: String, onStateChange: @escaping (CGFloat?, Bool, Bool) -> Void) {
            self.htmlTemplate = htmlTemplate
            self.onStateChange = onStateChange
        }

        func cancel() {
            throttleTask?.cancel()
            throttleTask = nil
        }

        func scheduleUpdate(code: String, isStreaming: Bool, isDark: Bool) {
            latestCode = code
            latestStreaming = isStreaming
            latestDark = isDark
            let key = "\(isDark ? 1 : 0)|\(isStreaming ? 1 : 0)|\(code)"
            guard pageLoaded, key != lastRenderedKey else { return }

            throttleTask?.cancel()
            throttleTask = Task { [weak self] in
                if isStreaming {
                    try? await Task.sleep(for: .milliseconds(120))
                }
                guard !Task.isCancelled, let self else { return }
                await self.renderCurrent()
            }
        }

        private func renderCurrent() async {
            guard let webView, pageLoaded else { return }
            let key = "\(latestDark ? 1 : 0)|\(latestStreaming ? 1 : 0)|\(latestCode)"
            lastRenderedKey = key
            let js = "return await window.__renderMermaid(code, dark, allowPrefix);"
            let args: [String: Any] = [
                "code": latestCode,
                "dark": latestDark,
                "allowPrefix": latestStreaming,
            ]
            _ = try? await webView.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page)
        }

        nonisolated func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            MainActor.assumeIsolated {
                let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
                let isInitialOther = navigationAction.navigationType == .other
                if !self.didAllowInitialLoad,
                   isMainFrame,
                   isInitialOther,
                   navigationAction.request.url == WebRenderSecurity.mermaidPageURL {
                    self.didAllowInitialLoad = true
                    decisionHandler(.allow)
                } else {
                    decisionHandler(.cancel)
                }
            }
        }

        nonisolated func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            nil
        }

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                self.pageLoaded = true
                await self.renderCurrent()
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                self.hasValidDiagram = false
                self.onStateChange(nil, false, true)
            }
        }

        nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in
                self.hasValidDiagram = false
                self.onStateChange(nil, false, true)
            }
        }

        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            Task { @MainActor in
                self.pageLoaded = false
                self.didAllowInitialLoad = false
                self.lastRenderedKey = ""
                webView.load(URLRequest(url: WebRenderSecurity.mermaidPageURL))
            }
        }

        nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated {
                guard let body = message.body as? [String: Any] else { return }
                let ok = body["ok"] as? Bool ?? false
                let height = (body["height"] as? NSNumber).map { CGFloat($0.doubleValue) }
                let streamingMsg = body["streaming"] as? Bool ?? false
                let emptyMsg = body["empty"] as? Bool ?? false
                if ok {
                    self.hasValidDiagram = true
                    self.onStateChange(height, true, false)
                } else if emptyMsg {
                    self.hasValidDiagram = false
                    self.onStateChange(nil, false, false)
                } else if streamingMsg {
                    // Keep whatever valid prefix diagram was already drawn during streaming.
                    self.onStateChange(nil, self.hasValidDiagram, false)
                } else {
                    self.hasValidDiagram = false
                    self.onStateChange(nil, false, true)
                }
            }
        }
    }
}

@MainActor
private final class WeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(target: WKScriptMessageHandler) { self.target = target }
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            target?.userContentController(userContentController, didReceive: message)
        }
    }
}

/// Serves only the initial offline HTML template (with explicit CSP headers) and strictly allowlisted bundle assets.
final class OfflineBundleSchemeHandler: NSObject, WKURLSchemeHandler {
    private let pageFilename: String
    private let html: String
    private let csp: String

    init(pageFilename: String, html: String, csp: String) {
        self.pageFilename = pageFilename
        self.html = html
        self.csp = csp
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme?.lowercased() == WebRenderSecurity.scheme,
              url.host?.lowercased() == WebRenderSecurity.host else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }

        let filename = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        let payload: (data: Data, mimeType: String)? = {
            if filename == pageFilename {
                return (Data(html.utf8), "text/html; charset=utf-8")
            }
            guard WebRenderSecurity.isAllowedBundleAsset(filename),
                  let assetURL = Self.resolveBundleURL(for: filename),
                  let data = try? Data(contentsOf: assetURL) else {
                return nil
            }
            return (data, Self.mimeType(for: filename))
        }()

        guard let payload else {
            urlSchemeTask.didFailWithError(URLError(.noPermissionsToReadFile))
            return
        }

        let headers: [String: String] = [
            "Content-Type": payload.mimeType,
            "Content-Length": String(payload.data.count),
            "Content-Security-Policy": csp,
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
        ]
        if let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) {
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(payload.data)
            urlSchemeTask.didFinish()
        } else {
            urlSchemeTask.didFailWithError(URLError(.unknown))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}

    private static func resolveBundleURL(for filename: String) -> URL? {
        let url = URL(fileURLWithPath: filename)
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        if let direct = Bundle.main.url(forResource: name, withExtension: ext) {
            return direct
        }
        return Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "WebRender")
    }

    private static func mimeType(for filename: String) -> String {
        if filename.hasSuffix(".js") { return "application/javascript; charset=utf-8" }
        if filename.hasSuffix(".css") { return "text/css; charset=utf-8" }
        if filename.hasSuffix(".woff2") { return "font/woff2" }
        return "application/octet-stream"
    }
}
