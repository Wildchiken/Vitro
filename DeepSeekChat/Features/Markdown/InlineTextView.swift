import SwiftUI
import UIKit

// MARK: - Inline Text + Inline Math + Citations

struct CitationPillAttribute: TextAttribute {}

/// Renders soft-blue citation capsules and gently reveals newly streamed trailing glyphs.
struct MarkdownTextRenderer: TextRenderer, Animatable {
    var fill: Color
    var stableGlyphCount: Int
    var totalGlyphCount: Int
    var revealProgress: Double

    var animatableData: Double {
        get { revealProgress }
        set { revealProgress = newValue }
    }

    var displayPadding: EdgeInsets {
        EdgeInsets(top: 2, leading: 4, bottom: 2, trailing: 4)
    }

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var cursor = 0
        let span = max(1, totalGlyphCount - stableGlyphCount)
        let shouldReveal = stableGlyphCount != .max && revealProgress < 0.999

        for line in layout {
            for run in line {
                let runCount = run.count
                if run[CitationPillAttribute.self] != nil {
                    let bounds = run.typographicBounds.rect
                    let pillHeight = max(12, bounds.height - 0.5)
                    let pillWidth = max(bounds.width + 6, pillHeight + 1)
                    let pillRect = CGRect(
                        x: bounds.midX - pillWidth / 2,
                        y: bounds.midY - pillHeight / 2,
                        width: pillWidth,
                        height: pillHeight
                    )
                    let path = Path(roundedRect: pillRect, cornerRadius: pillHeight / 2)
                    if shouldReveal && cursor >= stableGlyphCount {
                        let local = Double(cursor - stableGlyphCount) / Double(span)
                        let alpha = min(1, max(0, revealProgress * 1.45 - local * 0.45))
                        var copy = ctx
                        copy.opacity = alpha
                        copy.fill(path, with: .color(fill))
                    } else {
                        ctx.fill(path, with: .color(fill))
                    }
                }

                if !shouldReveal || cursor + runCount <= stableGlyphCount {
                    ctx.draw(run)
                } else {
                    let split = max(0, stableGlyphCount - cursor)
                    if split > 0 {
                        ctx.draw(run[0..<split])
                    }
                    for index in split..<runCount {
                        let glyphIndex = cursor + index
                        let local = Double(glyphIndex - stableGlyphCount) / Double(span)
                        let alpha = min(1, max(0, revealProgress * 1.45 - local * 0.45))
                        var copy = ctx
                        copy.opacity = alpha
                        copy.draw(run[index])
                    }
                }
                cursor += runCount
            }
        }
    }
}

struct InlineTextView: View {
    var nodes: [MarkdownInline]
    var fontSize: CGFloat
    var weight: Font.Weight
    var style: MarkdownStyle
    var sources: [Source]
    var isStreaming: Bool = false
    var allowNativeSelection: Bool = true
    /// Off in narrow table cells, where the padding can wrap onto a line of its own as an empty grey sliver.
    var padsInlineCode: Bool = true

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.markdownImageExport) private var imageExport
    @Environment(\.findHighlight) private var findHighlight
    @State private var renderedMath: [MathRenderKey: MathSnapshot] = [:]
    @State private var stableGlyphCount: Int
    @State private var trackedGlyphTotal: Int
    @State private var revealProgress: Double

    init(
        nodes: [MarkdownInline],
        fontSize: CGFloat,
        weight: Font.Weight,
        style: MarkdownStyle,
        sources: [Source],
        isStreaming: Bool = false,
        allowNativeSelection: Bool = true,
        padsInlineCode: Bool = true
    ) {
        self.nodes = nodes
        self.fontSize = fontSize
        self.weight = weight
        self.style = style
        self.sources = sources
        self.isStreaming = isStreaming
        self.allowNativeSelection = allowNativeSelection
        self.padsInlineCode = padsInlineCode
        let estimate = Self.estimateGlyphCount(nodes, sources: sources)
        _stableGlyphCount = State(initialValue: isStreaming ? 0 : .max)
        _trackedGlyphTotal = State(initialValue: estimate)
        _revealProgress = State(initialValue: isStreaming ? 0 : 1)
    }

    private var isDark: Bool { colorScheme == .dark }

    private var estimatedGlyphCount: Int {
        Self.estimateGlyphCount(nodes, sources: sources)
    }

    private static func estimateGlyphCount(_ list: [MarkdownInline], sources: [Source]) -> Int {
        var total = 0
        for node in list {
            switch node {
            case let .text(str):
                total += str.count
            case .softBreak, .hardBreak:
                total += 1
            case let .code(code):
                total += code.count + 2
            case let .emphasis(children), let .strong(children), let .strikethrough(children):
                total += estimateGlyphCount(children, sources: sources)
            case let .link(_, _, children):
                total += estimateGlyphCount(children, sources: sources)
            case let .image(_, alt):
                total += alt.count
            case let .math(tex):
                total += max(1, min(tex.count, 4))
            case let .citation(index):
                if sources.contains(where: { $0.index == index }) {
                    total += String(index).count + 3
                }
            }
        }
        return total
    }

    private var mathKeys: [MathRenderKey] {
        var keys: [MathRenderKey] = []
        collectMath(nodes, into: &keys)
        return keys
    }

    private func collectMath(_ list: [MarkdownInline], into keys: inout [MathRenderKey]) {
        let muted = style == .thinking
        for node in list {
            switch node {
            case let .math(tex):
                keys.append(MathRenderKey(latex: tex, displayMode: false, fontSize: fontSize, isDark: isDark, isMuted: muted))
            case let .emphasis(children), let .strong(children), let .strikethrough(children):
                collectMath(children, into: &keys)
            case let .link(_, _, children):
                collectMath(children, into: &keys)
            default:
                break
            }
        }
    }

    private var renderSignature: Int {
        var hasher = Hasher()
        hasher.combine(nodes)
        hasher.combine(Int((fontSize * 10).rounded()))
        hasher.combine(style)
        hasher.combine(isDark)
        hasher.combine(findHighlight)
        hasher.combine(sources.map(\.index))
        for key in mathKeys {
            hasher.combine(key)
            hasher.combine(renderedMath[key] != nil || MathSnapshotStore.shared.cachedSnapshot(for: key) != nil)
            hasher.combine(MathSnapshotStore.shared.hasFailed(key))
        }
        return hasher.finalize()
    }

    var body: some View {
        Group {
            if let imageExport {
                StillAttributedText(attributedText: stillText(for: imageExport))
            } else if !isStreaming && allowNativeSelection {
                SelectableAttributedText(
                    attributedText: FindHighlight.marked(findHighlight, MarkdownAttributedBuilder.build(
                        nodes: nodes,
                        fontSize: fontSize,
                        weight: weight,
                        style: style,
                        sources: sources,
                        isDark: isDark,
                        renderedMath: renderedMath
                    )),
                    renderSignature: renderSignature,
                    fillAvailableWidth: true
                )
            } else {
                buildText()
                    .lineSpacing(style.lineSpacing)
                    .textRenderer(MarkdownTextRenderer(
                        fill: Color.toggleOnFill,
                        stableGlyphCount: reduceMotion || !isStreaming ? .max : stableGlyphCount,
                        totalGlyphCount: max(trackedGlyphTotal, 1),
                        revealProgress: reduceMotion || !isStreaming ? 1 : revealProgress
                    ))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear {
            if isStreaming && !reduceMotion && revealProgress < 1 {
                withAnimation(DSMotion.streamReveal) { revealProgress = 1 }
            }
        }
            .onChange(of: estimatedGlyphCount) { oldCount, newCount in
                guard isStreaming, !reduceMotion else {
                    stableGlyphCount = .max
                    trackedGlyphTotal = newCount
                    revealProgress = 1
                    return
                }
                if newCount > oldCount {
                    stableGlyphCount = max(0, oldCount)
                    trackedGlyphTotal = newCount
                    revealProgress = 0
                    withAnimation(DSMotion.streamReveal) { revealProgress = 1 }
                } else {
                    trackedGlyphTotal = newCount
                }
            }
            .onChange(of: isStreaming) { _, streaming in
                if !streaming {
                    stableGlyphCount = .max
                    revealProgress = 1
                }
            }
            .task(id: mathKeys) {
                var seen = Set<MathRenderKey>()
                var missing: [MathRenderKey] = []
                for key in mathKeys where seen.insert(key).inserted {
                    if let cached = MathSnapshotStore.shared.cachedSnapshot(for: key) {
                        renderedMath[key] = cached
                    } else if renderedMath[key] == nil {
                        missing.append(key)
                    }
                }
                if renderedMath.count > seen.count + 16 {
                    renderedMath = renderedMath.filter { seen.contains($0.key) }
                }
                for key in missing {
                    if Task.isCancelled { break }
                    if let snap = await MathSnapshotStore.shared.renderSnapshot(for: key), !Task.isCancelled {
                        renderedMath[key] = snap
                    }
                }
            }
    }

    /// The text for a still picture. Formulas with no picture yet are reported to the exporter.
    private func stillText(for export: MarkdownImageExport) -> NSAttributedString {
        for key in mathKeys where MathSnapshotStore.shared.cachedSnapshot(for: key) == nil {
            export.needs(key)
        }
        let text = NSMutableAttributedString(attributedString: MarkdownAttributedBuilder.build(
            nodes: nodes,
            fontSize: fontSize,
            weight: weight,
            style: style,
            sources: sources,
            isDark: isDark,
            renderedMath: [:],
            padsInlineCode: padsInlineCode
        ))
        // Drawn outside a text view, a link attribute turns the text system blue instead of the link color it
        // already has. Nothing in a picture can be tapped.
        text.removeAttribute(.link, range: NSRange(location: 0, length: text.length))
        return text
    }

    private func buildText() -> Text {
        var segments: [Text] = []
        var buffer = AttributedString()
        var lastWasCitation = false

        func flushAttributed() {
            if !buffer.characters.isEmpty {
                FindHighlight.mark(findHighlight, in: &buffer)
                segments.append(Text(buffer))
                buffer = AttributedString()
            }
        }

        func append(_ node: MarkdownInline, italic: Bool, bold: Bool, strike: Bool, linkURL: URL?) {
            switch node {
            case let .text(str):
                if !str.isEmpty && lastWasCitation {
                    if CitationTypography.needsTrailingSpace(before: str) {
                        buffer.append(styledString("\u{2005}", italic: italic, bold: bold, strike: strike, linkURL: linkURL))
                    }
                    lastWasCitation = false
                }
                buffer.append(styledString(str, italic: italic, bold: bold, strike: strike, linkURL: linkURL))
                if !str.isEmpty {
                    lastWasCitation = false
                }
            case .softBreak, .hardBreak:
                buffer.append(AttributedString("\n"))
                lastWasCitation = false
            case let .code(code):
                if lastWasCitation {
                    buffer.append(styledString("\u{2005}", italic: italic, bold: bold, strike: strike, linkURL: linkURL))
                    lastWasCitation = false
                }
                // Non-breaking padding: a plain space let lines wrap between the padding and the code,
                // leaving a stray grey sliver at the end of the previous line.
                var part = AttributedString(padsInlineCode ? "\u{202F}\(code)\u{202F}" : code)
                part.font = .system(size: max(11, fontSize * 0.875), design: .monospaced)
                part.foregroundColor = style.textColor
                part.backgroundColor = Color.inlineCodeFill
                if let linkURL { part.link = linkURL }
                buffer.append(part)
                lastWasCitation = false
            case let .emphasis(children):
                children.forEach { append($0, italic: true, bold: bold, strike: strike, linkURL: linkURL) }
            case let .strong(children):
                children.forEach { append($0, italic: italic, bold: true, strike: strike, linkURL: linkURL) }
            case let .strikethrough(children):
                children.forEach { append($0, italic: italic, bold: bold, strike: true, linkURL: linkURL) }
            case let .link(rawURL, _, children):
                let resolved = linkURL ?? safeLinkURL(rawURL)
                children.forEach { append($0, italic: italic, bold: bold, strike: strike, linkURL: resolved) }
            case let .image(_, alt):
                if !alt.isEmpty {
                    if lastWasCitation {
                        if CitationTypography.needsTrailingSpace(before: alt) {
                            buffer.append(styledString("\u{2005}", italic: italic, bold: bold, strike: strike, linkURL: linkURL))
                        }
                        lastWasCitation = false
                    }
                    buffer.append(styledString(alt, italic: italic, bold: bold, strike: strike, linkURL: linkURL))
                    lastWasCitation = false
                }
            case let .math(tex):
                if lastWasCitation {
                    buffer.append(styledString("\u{2005}", italic: italic, bold: bold, strike: strike, linkURL: linkURL))
                    lastWasCitation = false
                }
                let key = MathRenderKey(latex: tex, displayMode: false, fontSize: fontSize, isDark: isDark, isMuted: style == .thinking)
                if MathSnapshotStore.shared.hasFailed(key) {
                    var part = AttributedString(tex)
                    part.font = .system(size: max(11, fontSize * 0.875), design: .monospaced)
                    part.foregroundColor = style.textColor
                    buffer.append(part)
                } else {
                    let snap = renderedMath[key]
                        ?? MathSnapshotStore.shared.cachedSnapshot(for: key)
                        ?? MathSnapshotStore.placeholderSnapshot(for: key)
                    flushAttributed()
                    segments.append(Text(Image(uiImage: snap.image)).baselineOffset(snap.baselineOffset))
                }
                lastWasCitation = false
            case let .citation(index):
                // Unknown citation indices render nothing.
                guard sources.contains(where: { $0.index == index }) else { return }
                flushAttributed()
                // Clear non-breaking visual breathing room after text or inline math so capsules never collide or strand on a new line.
                if !segments.isEmpty {
                    let gap = lastWasCitation ? "\u{2060}\u{00A0}\u{2060}" : "\u{2060}\u{202F}\u{2060}"
                    segments.append(Text(gap))
                }
                var badge = AttributedString("\(index)")
                badge.font = .system(size: max(10, round(fontSize * 0.62)), weight: .semibold, design: .rounded)
                badge.foregroundColor = Color.brandText
                badge.baselineOffset = 2
                badge.link = URL(string: "citation://\(index)")
                segments.append(Text(badge).customAttribute(CitationPillAttribute()))
                segments.append(Text("\u{2060}"))
                lastWasCitation = true
            }
        }

        for node in nodes {
            append(node, italic: false, bold: false, strike: false, linkURL: nil)
        }
        flushAttributed()

        if segments.isEmpty { return Text("") }
        return segments.dropFirst().reduce(segments[0]) { acc, part in
            Text("\(acc)\(part)")
        }
    }

    private func styledString(_ text: String, italic: Bool, bold: Bool, strike: Bool, linkURL: URL?) -> AttributedString {
        var part = AttributedString(text)
        let resolvedWeight: Font.Weight = bold ? .semibold : weight
        var font = Font.system(size: fontSize, weight: resolvedWeight)
        if italic { font = font.italic() }
        part.font = font
        part.foregroundColor = linkURL != nil ? Color.brandText : style.textColor
        if strike { part.strikethroughStyle = .single }
        if let linkURL {
            part.link = linkURL
            part.underlineStyle = .single
        }
        return part
    }
}

// MARK: - URL Safety

func safeWebURL(_ raw: String) -> URL? {
    guard let url = URL(string: raw),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = url.host, !host.isEmpty else { return nil }
    return url
}

func safeLinkURL(_ raw: String) -> URL? {
    guard let url = URL(string: raw),
          let scheme = url.scheme?.lowercased() else { return nil }
    if scheme == "http" || scheme == "https" {
        return url.host?.isEmpty == false ? url : nil
    }
    if scheme == "mailto" { return url }
    return nil
}
