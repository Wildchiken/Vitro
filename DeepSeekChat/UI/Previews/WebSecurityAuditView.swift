#if DEBUG
import Foundation
import SwiftUI
import WebKit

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

struct UnprotectedControlWebView: UIViewRepresentable {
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

struct AuditHTMLProbeWebView: UIViewRepresentable {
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
