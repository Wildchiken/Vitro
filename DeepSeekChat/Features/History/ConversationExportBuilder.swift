import Foundation

/// Pure-Foundation builders for exporting conversations as standalone Markdown or editorial HTML (PDF print source).
enum ConversationExportBuilder {
    static func sanitizedFilename(title: String, fallback: String = "DeepSeek", ext: String) -> String {
        let cleaned = title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\r\n\t"))
            .joined(separator: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        let stem = cleaned.isEmpty ? fallback : String(cleaned.prefix(60))
        return "\(stem).\(ext)"
    }

    @MainActor
    private static func assistantExportBody(for reply: AssistantMessage) -> String {
        let layout = ReplyLayoutBuilder.build(reply, streaming: false)
        let notice = ReplyNotice.describe(reply)
        if reply.stopReason == .refusal {
            return notice?.text ?? ""
        }
        return [layout.answer?.text, notice?.presentation == .response ? notice?.text : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Formats the active branch of a session into clean Markdown (`nil` if the conversation has no turns).
    @MainActor
    static func markdownDocument(for session: Session, locale: AppLocale = .enUS) -> String? {
        let path = Branches.visibleMessages(session)
        guard !path.isEmpty else { return nil }
        let userHeading = locale == .zhCN ? "用户" : "User"
        let assistantHeading = "DeepSeek"

        var sections: [String] = []
        let trimmedTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTitle.isEmpty {
            sections.append("# \(trimmedTitle)")
        }
        for message in path {
            switch message {
            case let .user(user):
                var parts: [String] = ["## \(userHeading)"]
                if !user.files.isEmpty {
                    parts.append(user.files.map { "[\($0.name)]" }.joined(separator: " "))
                }
                if !user.content.isEmpty {
                    parts.append(user.content)
                }
                if parts.count > 1 {
                    sections.append(parts.joined(separator: "\n\n"))
                }
            case let .assistant(reply):
                let body = assistantExportBody(for: reply)
                if !body.isEmpty {
                    sections.append("## \(assistantHeading)\n\n\(body)")
                }
            }
        }
        return sections.isEmpty ? nil : sections.joined(separator: "\n\n---\n\n")
    }

    /// Formats the active branch into calm, paper-first HTML ready for `UIMarkupTextPrintFormatter` PDF export.
    @MainActor
    static func editorialHTML(for session: Session, locale: AppLocale = .zhCN) -> String? {
        let path = Branches.visibleMessages(session)
        guard !path.isEmpty else { return nil }

        let fallbackTitle = L10n.t("untitledChat", locale: locale)
        let rawTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.isEmpty ? fallbackTitle : rawTitle

        let formatter = DateFormatter()
        formatter.locale = locale.foundationLocale
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let dateString = formatter.string(from: session.updatedAt)

        let userLabel = escapeHTML(L10n.t("exportRoleUser", locale: locale))
        let assistantLabel = escapeHTML(L10n.t("exportRoleAssistant", locale: locale))

        var turnsHTML: [String] = []
        for message in path {
            switch message {
            case let .user(user):
                var parts: [String] = []
                if !user.files.isEmpty {
                    let tags = user.files.map { "<span class=\"chip\">\(escapeHTML($0.name))</span>" }.joined(separator: " ")
                    parts.append("<p class=\"files\">\(tags)</p>")
                }
                if !user.content.isEmpty {
                    parts.append(renderBlocksHTML(MarkdownBlockParser.parse(user.content)))
                }
                if !parts.isEmpty {
                    turnsHTML.append("""
                    <section class="turn user">
                      <div class="role">\(userLabel)</div>
                      <div class="user-bubble">\(parts.joined(separator: "\n"))</div>
                    </section>
                    """)
                }
            case let .assistant(reply):
                let body = assistantExportBody(for: reply)
                if !body.isEmpty {
                    let modelBadge = reply.model.map { " · \(escapeHTML(AppSettings.modelDisplayInfo(for: $0).name))" } ?? ""
                    turnsHTML.append("""
                    <section class="turn assistant">
                      <div class="role">\(assistantLabel)<span class="meta">\(modelBadge)</span></div>
                      <div class="prose">\(renderBlocksHTML(MarkdownBlockParser.parse(body)))</div>
                    </section>
                    """)
                }
            }
        }

        guard !turnsHTML.isEmpty else { return nil }
        return """
        <!doctype html>
        <html lang="\(locale == .zhCN ? "zh-Hans" : "en")">
        <head>
          <meta charset="utf-8">
          <title>\(escapeHTML(title))</title>
          <style>
            body {
              font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", "Helvetica Neue", sans-serif;
              font-size: 11.5pt;
              line-height: 1.65;
              color: #14171F;
              margin: 0;
              padding: 0;
            }
            header {
              border-bottom: 1px solid #E5E7EB;
              padding-bottom: 12pt;
              margin-bottom: 18pt;
            }
            h1.doc-title {
              font-size: 18pt;
              font-weight: 600;
              margin: 0 0 4pt 0;
              color: #0F1115;
            }
            .doc-meta {
              font-size: 9pt;
              color: #6B7280;
            }
            .turn {
              margin-bottom: 18pt;
              page-break-inside: avoid;
            }
            .role {
              font-size: 9pt;
              font-weight: 600;
              color: #6B7280;
              margin-bottom: 5pt;
            }
            .role .meta { font-weight: 400; color: #9CA3AF; }
            .user-bubble {
              background: #F4F5F7;
              border-radius: 10pt;
              padding: 10pt 12pt;
            }
            .chip {
              display: inline-block;
              background: #E5E7EB;
              border-radius: 4pt;
              padding: 2pt 6pt;
              font-size: 9pt;
              margin-right: 4pt;
            }
            p { margin: 0 0 8pt 0; }
            p:last-child { margin-bottom: 0; }
            h1, h2, h3, h4, h5, h6 { margin: 12pt 0 6pt 0; font-weight: 600; color: #0F1115; }
            h1 { font-size: 15pt; }
            h2 { font-size: 13.5pt; }
            h3 { font-size: 12pt; }
            code {
              font-family: "SF Mono", Menlo, monospace;
              font-size: 9.5pt;
              background: #F3F4F6;
              padding: 1pt 4pt;
              border-radius: 3pt;
            }
            pre {
              background: #F8F9FA;
              border: 1px solid #E5E7EB;
              border-radius: 8pt;
              padding: 9pt 11pt;
              overflow-wrap: break-word;
              white-space: pre-wrap;
              page-break-inside: avoid;
            }
            pre code { background: transparent; padding: 0; font-size: 9pt; }
            blockquote {
              margin: 8pt 0;
              padding-left: 10pt;
              border-left: 2.5pt solid #D1D5DB;
              color: #4B5563;
            }
            ul, ol { margin: 6pt 0; padding-left: 18pt; }
            li { margin: 2pt 0; }
            table {
              width: 100%;
              border-collapse: collapse;
              margin: 10pt 0;
              font-size: 10pt;
              page-break-inside: avoid;
            }
            th, td {
              border: 1px solid #E5E7EB;
              padding: 5pt 8pt;
              text-align: left;
            }
            th { background: #F8F9FA; font-weight: 600; }
            hr { border: none; border-top: 1px solid #E5E7EB; margin: 14pt 0; }
          </style>
        </head>
        <body>
          <header>
            <h1 class="doc-title">\(escapeHTML(title))</h1>
            <div class="doc-meta">\(escapeHTML(dateString))</div>
          </header>
          \(turnsHTML.joined(separator: "\n"))
        </body>
        </html>
        """
    }

    // MARK: - AST to HTML

    private static func renderBlocksHTML(_ blocks: [MarkdownBlock]) -> String {
        blocks.map(renderBlockHTML).joined(separator: "\n")
    }

    private static func renderBlockHTML(_ block: MarkdownBlock) -> String {
        switch block {
        case let .paragraph(raw):
            return "<p>\(renderInlinesHTML(MarkdownInlineParser.parse(raw)))</p>"
        case let .heading(level, text):
            let clamped = min(max(level, 1), 6)
            return "<h\(clamped)>\(renderInlinesHTML(MarkdownInlineParser.parse(text)))</h\(clamped)>"
        case let .code(language, code, _):
            let cls = language.isEmpty ? "" : " class=\"language-\(escapeHTML(language))\""
            return "<pre><code\(cls)>\(escapeHTML(code))</code></pre>"
        case let .math(tex, _):
            return "<pre><code>\(escapeHTML(tex))</code></pre>"
        case let .quote(inner):
            return "<blockquote>\(renderBlocksHTML(inner))</blockquote>"
        case let .list(ordered, start, items):
            let tag = ordered ? "ol" : "ul"
            let startAttr = (ordered && start != 1) ? " start=\"\(start)\"" : ""
            let body = items.map { item -> String in
                let prefix = item.checked.map { $0 ? "[x] " : "[ ] " } ?? ""
                return "<li>\(prefix)\(renderBlocksHTML(item.blocks))</li>"
            }.joined(separator: "\n")
            return "<\(tag)\(startAttr)>\(body)</\(tag)>"
        case let .table(table):
            let header = table.header.map { "<th>\(renderInlinesHTML(MarkdownInlineParser.parse($0)))</th>" }.joined()
            let rows = table.rows.map { row in
                "<tr>\(row.map { "<td>\(renderInlinesHTML(MarkdownInlineParser.parse($0)))</td>" }.joined())</tr>"
            }.joined(separator: "\n")
            return "<table><thead><tr>\(header)</tr></thead><tbody>\(rows)</tbody></table>"
        case .thematicBreak:
            return "<hr>"
        }
    }

    private static func renderInlinesHTML(_ nodes: [MarkdownInline]) -> String {
        nodes.map { node in
            switch node {
            case let .text(text): escapeHTML(text)
            case .softBreak, .hardBreak: "<br>"
            case let .code(code): "<code>\(escapeHTML(code))</code>"
            case let .emphasis(children): "<em>\(renderInlinesHTML(children))</em>"
            case let .strong(children): "<strong>\(renderInlinesHTML(children))</strong>"
            case let .strikethrough(children): "<del>\(renderInlinesHTML(children))</del>"
            case let .link(url, _, children): "<a href=\"\(escapeHTML(url))\">\(renderInlinesHTML(children))</a>"
            case let .image(_, alt): escapeHTML(alt)
            case let .math(tex): "<code>\(escapeHTML(tex))</code>"
            case let .citation(index): "<sup>[\(index)]</sup>"
            }
        }.joined()
    }

    static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
