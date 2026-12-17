import SwiftUI
import UIKit

enum MarkdownStyle: Hashable, Sendable {
    case body
    case thinking

    var baseFontSize: CGFloat {
        switch self {
        case .body: 16.5
        case .thinking: 13
        }
    }

    var textColor: Color {
        switch self {
        case .body: Color.primaryText
        case .thinking: Color.secondaryText
        }
    }

    var lineSpacing: CGFloat {
        switch self {
        case .body: 6.5
        case .thinking: 4.5
        }
    }

    var blockSpacing: CGFloat {
        switch self {
        case .body: 15
        case .thinking: 7
        }
    }
}

/// Native SwiftUI Markdown renderer (port of `Markdown.tsx`, `MarkdownAstRenderer.tsx`, `CodeBlock.tsx`).
/// Parses blocks and memoizes leaf inlines so streaming tokens only re-parse the changing block.
struct MarkdownView: View {
    private let markdown: String
    private let style: MarkdownStyle
    private let isStreaming: Bool
    private let sources: [Source]
    private let onCitationTap: ((Source) -> Void)?
    private let scrollMessageId: String?

    @Environment(\.openURL) private var parentOpenURL
    @State private var streamEngine = IncrementalMarkdownEngine()
    /// Paces the reveal across all paragraphs of this reply, so later ones wait for earlier ones.
    @State private var pacer = StreamPacer()
    /// A reply that also needs to know when its text has finished appearing shares its own pacer.
    @Environment(\.streamPacer) private var inheritedPacer

    init(
        _ markdown: String,
        style: MarkdownStyle = .body,
        isStreaming: Bool = false,
        sources: [Source] = [],
        scrollMessageId: String? = nil,
        onCitationTap: ((Source) -> Void)? = nil
    ) {
        self.markdown = markdown
        self.style = style
        self.isStreaming = isStreaming
        self.sources = sources
        self.scrollMessageId = scrollMessageId
        self.onCitationTap = onCitationTap
    }

    var body: some View {
        let blocks: [MarkdownBlock] = isStreaming
            ? streamEngine.parse(markdown, isStreaming: true)
            : MarkdownParseCache.blocks(for: markdown)
        BlockListView(
            blocks: blocks,
            style: style,
            isStreaming: isStreaming,
            sources: sources,
            scrollMessageId: scrollMessageId
        )
        .environment(\.streamPacer, inheritedPacer ?? pacer)
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == "citation", let index = Int(url.host ?? "") {
                if let source = sources.first(where: { $0.index == index }) {
                    if let onCitationTap {
                        onCitationTap(source)
                        return .handled
                    }
                    if let target = safeWebURL(source.url) {
                        parentOpenURL(target)
                        return .handled
                    }
                }
                return .discarded
            }
            if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                return .systemAction
            }
            return .discarded
        })
    }
}

// MARK: - Memoization cache

@MainActor
enum MarkdownParseCache {
    private final class BlocksBox {
        let blocks: [MarkdownBlock]
        init(_ blocks: [MarkdownBlock]) { self.blocks = blocks }
    }

    private final class InlinesBox {
        let inlines: [MarkdownInline]
        init(_ inlines: [MarkdownInline]) { self.inlines = inlines }
    }

    private static let blockCache: NSCache<NSString, BlocksBox> = {
        let c = NSCache<NSString, BlocksBox>()
        c.countLimit = 64
        return c
    }()

    private static let inlineCache: NSCache<NSString, InlinesBox> = {
        let c = NSCache<NSString, InlinesBox>()
        c.countLimit = 512
        return c
    }()

    static func blocks(for markdown: String) -> [MarkdownBlock] {
        let key = markdown as NSString
        if let cached = blockCache.object(forKey: key) { return cached.blocks }
        let parsed = MarkdownBlockParser.parse(markdown)
        blockCache.setObject(BlocksBox(parsed), forKey: key)
        return parsed
    }

    static func inlines(for raw: String) -> [MarkdownInline] {
        let key = raw as NSString
        if let cached = inlineCache.object(forKey: key) { return cached.inlines }
        let parsed = MarkdownInlineParser.parse(raw)
        inlineCache.setObject(InlinesBox(parsed), forKey: key)
        return parsed
    }
}

// MARK: - Block rendering

struct BlockListView: View {
    var blocks: [MarkdownBlock]
    var style: MarkdownStyle
    var isStreaming: Bool
    var sources: [Source]
    /// Set on a message's own block list, so "Find in Conversation" can scroll to a block of it.
    var scrollMessageId: String?

    var body: some View {
        VStack(alignment: .leading, spacing: style.blockSpacing) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                BlockItemView(
                    block: block,
                    style: style,
                    isStreaming: isStreaming && index == blocks.count - 1,
                    sources: sources
                )
                .equatable()
                .modifier(StreamingBlockRevealModifier(animateOnAppear: isStreaming && index == blocks.count - 1))
                .modifier(ScrollTargetID(id: scrollMessageId.map { ConversationFind.blockID($0, index) }))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Heights of laid-out messages and blocks by scroll identifier, used to place a found one on screen.
/// A plain class: recording a height must not redraw anything.
final class BlockHeights {
    var values: [String: CGFloat] = [:]
}

extension EnvironmentValues {
    @Entry var blockHeights: BlockHeights?
}

private struct ScrollTargetID: ViewModifier {
    var id: String?
    @Environment(\.blockHeights) private var heights

    func body(content: Content) -> some View {
        if let id {
            content
                .id(id)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { heights?.values[id] = $0 }
        } else {
            content
        }
    }
}

struct StreamingBlockRevealModifier: ViewModifier {
    var animateOnAppear: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    /// One structure whether or not the block animates: switching between two branches when a block stops
    /// being the last one would rebuild its views and cut short the text still being revealed in it.
    func body(content: Content) -> some View {
        let hidden = animateOnAppear && !reduceMotion && !appeared
        content
            .opacity(hidden ? 0 : 1)
            .offset(y: hidden ? 6 : 0)
            .onAppear {
                guard !appeared else { return }
                if animateOnAppear && !reduceMotion {
                    withAnimation(DSMotion.quickSpring) { appeared = true }
                } else {
                    appeared = true
                }
            }
    }
}

struct BlockItemView: View, Equatable {
    var block: MarkdownBlock
    var style: MarkdownStyle
    var isStreaming: Bool
    var sources: [Source]

    @ScaledMetric(relativeTo: .body) private var bodyBaseSize: CGFloat = 16.5
    @ScaledMetric(relativeTo: .footnote) private var thinkingBaseSize: CGFloat = 13

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.block == rhs.block && lhs.style == rhs.style
            && lhs.isStreaming == rhs.isStreaming && lhs.sources == rhs.sources
    }

    private var effectiveFontSize: CGFloat {
        style == .body ? bodyBaseSize : thinkingBaseSize
    }

    var body: some View {
        switch block {
        case let .paragraph(raw):
            let inlines = MarkdownParseCache.inlines(for: raw)
            ParagraphView(inlines: inlines, fontSize: effectiveFontSize, style: style, sources: sources, isStreaming: isStreaming)

        case let .heading(level, raw):
            let inlines = MarkdownParseCache.inlines(for: raw)
            let size = headingSize(level) * (effectiveFontSize / style.baseFontSize)
            InlineTextView(
                nodes: inlines,
                fontSize: size,
                weight: .semibold,
                style: style,
                sources: sources,
                isStreaming: isStreaming
            )
            .padding(.top, level <= 3 ? 6 : 2)

        case let .code(language, code, closed):
            CodeBlockView(
                language: language,
                code: code,
                isStreaming: isStreaming || !closed
            )

        case let .math(tex, _):
            MathBlockView(tex: tex, fontSize: effectiveFontSize, style: style)

        case let .quote(children):
            HStack(alignment: .top, spacing: 12) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondaryText.opacity(0.45))
                    .frame(width: 2.5)
                BlockListView(blocks: children, style: style, isStreaming: isStreaming, sources: sources)
            }
            .padding(.vertical, 2)

        case let .list(ordered, start, items):
            ListBlockView(ordered: ordered, start: start, items: items, style: style,
                          isStreaming: isStreaming, sources: sources)

        case let .table(table):
            TableBlockView(table: table, style: style, sources: sources)

        case .thematicBreak:
            Divider()
                .overlay(Color.hairline)
                .padding(.vertical, 6)
        }
    }

    private func headingSize(_ level: Int) -> CGFloat {
        if style == .thinking { return style.baseFontSize }
        switch level {
        case 1: return 23
        case 2: return 20
        case 3: return 17.5
        case 4: return 16.5
        default: return 15
        }
    }
}

// MARK: - Paragraphs (supporting standalone inline images)

struct ParagraphView: View {
    var inlines: [MarkdownInline]
    var fontSize: CGFloat
    var style: MarkdownStyle
    var sources: [Source]
    var isStreaming: Bool = false

    var body: some View {
        if inlines.contains(where: \.containsImage) {
            let segments = splitImages(inlines)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    switch segment {
                    case let .inlines(nodes):
                        InlineTextView(
                            nodes: nodes,
                            fontSize: fontSize,
                            weight: .regular,
                            style: style,
                            sources: sources,
                            isStreaming: isStreaming && index == segments.count - 1
                        )
                    case let .image(url, alt):
                        MarkdownImageView(urlString: url, alt: alt)
                    }
                }
            }
        } else {
            InlineTextView(nodes: inlines, fontSize: fontSize, weight: .regular, style: style, sources: sources, isStreaming: isStreaming)
        }
    }

    private enum Segment {
        case inlines([MarkdownInline])
        case image(url: String, alt: String)
    }

    private func splitImages(_ nodes: [MarkdownInline]) -> [Segment] {
        var result: [Segment] = []
        var buffer: [MarkdownInline] = []

        func flushBuffer() {
            if !buffer.isEmpty {
                result.append(.inlines(buffer))
                buffer.removeAll(keepingCapacity: true)
            }
        }

        func walk(_ node: MarkdownInline) {
            switch node {
            case let .image(url, alt):
                flushBuffer()
                result.append(.image(url: url, alt: alt))
            case let .link(url, title, children) where children.contains(where: \.containsImage):
                for child in children { walk(child) }
                _ = url; _ = title
            default:
                buffer.append(node)
            }
        }

        nodes.forEach(walk)
        flushBuffer()
        return result
    }
}

// MARK: - Preview

#Preview {
    let sampleSources = [
        Source(url: "https://www.deepseek.com", title: "DeepSeek", siteName: "deepseek.com",
               publishedAt: nil, snippet: "Example site", siteIcon: nil, index: 1),
        Source(url: "https://github.com/deepseek-ai/chat-demo", title: "chat-demo", siteName: "github.com",
               publishedAt: nil, snippet: "Reference web client", siteIcon: nil, index: 2),
    ]
    let sample = """
    # DeepSeek Native Markdown

    Inline math like $E = mc^2$ renders cleanly alongside **bold**, *italic*, ~~strike~~, `inlineCode()`, and citations[citation:1][citation:2]. Prices like $5 and $10 stay text.

    $$
    \\int_0^\\infty e^{-x^2}\\,dx = \\frac{\\sqrt{\\pi}}{2}
    $$

    - First item
      - Nested item
    - [x] Task completed
    - [ ] Task pending

    > Quoted note with **emphasis** inside.

    | Feature | Status | Notes |
    | :--- | :---: | ---: |
    | Streaming | Ready | 60ms batch |
    | KaTeX | Ready | Offscreen snapshot |

    ```swift
    @MainActor
    func greet(_ name: String) -> Int {
        print("Hello, \\(name)")
        return 42
    }
    ```

    ```mermaid
    flowchart LR
      A[SSE Stream] --> B[ReplyLayout] --> C[MarkdownView]
    ```
    """
    ScrollView {
        MarkdownView(sample, sources: sampleSources)
            .padding()
    }
}
