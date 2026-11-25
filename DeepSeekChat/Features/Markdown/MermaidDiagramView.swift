import SwiftUI
import WebKit

/// Renders a Mermaid code block via bundled `mermaid.min.js` inside a transparent, auto-sized WKWebView
/// (port of chat-demo `MermaidDiagram.tsx` + `services/markdown/mermaid.ts`).
struct MermaidDiagramView: View {
    var code: String
    var isStreaming: Bool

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
                }
            )
            .frame(height: hasDiagram ? max(renderedHeight, 40) : 160)
            .opacity(hasDiagram ? 1 : 0)

            if !hasDiagram {
                statusOverlay
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var statusOverlay: some View {
        if !isStreaming && trimmedEmpty {
            Text(tr("mermaidEmpty"))
                .font(.footnote)
                .foregroundStyle(Color.secondaryText)
        } else if !isStreaming && failed {
            VStack(spacing: DSSpacing.xs) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.headline)
                    .foregroundStyle(Color.secondaryText)
                Text(tr("mermaidRenderFail"))
                    .font(DSFont.meta)
                    .foregroundStyle(Color.secondaryText)
            }
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(tr("mermaidLoading"))
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryText)
            }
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

    var body: some View {
        NavigationStack {
            ZStack {
                Color.chatBackground.ignoresSafeArea()
                MermaidWebView(
                    code: code,
                    isStreaming: false,
                    isDark: colorScheme == .dark,
                    zoomable: true,
                    onStateChange: { _, valid, didFail in
                        hasDiagram = valid
                        failed = didFail
                    }
                )
                .opacity(hasDiagram ? 1 : 0)

                if !hasDiagram {
                    if failed {
                        VStack(spacing: DSSpacing.sm) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(.title2)
                                .foregroundStyle(Color.secondaryText)
                            Text(tr("mermaidRenderFail"))
                                .font(DSFont.rowTitle)
                                .foregroundStyle(Color.secondaryText)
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

        context.coordinator.webView = webView
        context.coordinator.scheduleUpdate(code: code, isStreaming: isStreaming, isDark: isDark)
        webView.loadHTMLString(context.coordinator.htmlTemplate, baseURL: Bundle.main.resourceURL)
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
              return code.replace(/<((?:img|image)\\s+)/gi, '&lt;$1');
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
                container.innerHTML = svg;
                const rect = container.getBoundingClientRect();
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
                      container.innerHTML = svg;
                      const rect = container.getBoundingClientRect();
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
    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        weak var webView: WKWebView?
        let htmlTemplate: String
        var onStateChange: (CGFloat?, Bool, Bool) -> Void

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

        nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                self.pageLoaded = true
                await self.renderCurrent()
            }
        }

        nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            Task { @MainActor in
                self.pageLoaded = false
                self.lastRenderedKey = ""
                webView.loadHTMLString(self.htmlTemplate, baseURL: Bundle.main.resourceURL)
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
