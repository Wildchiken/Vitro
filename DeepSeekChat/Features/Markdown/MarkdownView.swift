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

    @Environment(\.openURL) private var parentOpenURL
    @State private var streamEngine = IncrementalMarkdownEngine()

    init(
        _ markdown: String,
        style: MarkdownStyle = .body,
        isStreaming: Bool = false,
        sources: [Source] = [],
        onCitationTap: ((Source) -> Void)? = nil
    ) {
        self.markdown = markdown
        self.style = style
        self.isStreaming = isStreaming
        self.sources = sources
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
            sources: sources
        )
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
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StreamingBlockRevealModifier: ViewModifier {
    var animateOnAppear: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    func body(content: Content) -> some View {
        if animateOnAppear && !reduceMotion {
            content
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared ? 0 : 6)
                .onAppear {
                    guard !appeared else { return }
                    withAnimation(DSMotion.quickSpring) { appeared = true }
                }
        } else {
            content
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

/// Bounded memory cache for explicitly user-loaded remote images so scrolling offscreen and back preserves them.
@MainActor
private final class RemoteImageMemoryCache {
    static let shared = RemoteImageMemoryCache()
    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    func image(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }

    func store(_ image: UIImage, for urlString: String) {
        let bytes: Int
        if let cg = image.cgImage {
            bytes = cg.bytesPerRow * cg.height
        } else {
            bytes = Int(image.size.width * image.size.height * 4)
        }
        cache.setObject(image, forKey: urlString as NSString, cost: max(1, bytes))
    }
}

private struct MarkdownImageView: View {
    var urlString: String
    var alt: String

    @Environment(\.displayScale) private var displayScale
    @State private var activeURLString: String
    @State private var loadState: RemoteImageLoadState = .idle
    @State private var decodedImage: UIImage?
    @State private var loadTask: Task<Void, Never>?

    init(urlString: String, alt: String) {
        self.urlString = urlString
        self.alt = alt
        _activeURLString = State(initialValue: urlString)
    }

    private var trimmedAlt: String {
        alt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayTitle: String {
        trimmedAlt.isEmpty ? tr("remoteImageDefaultAlt") : trimmedAlt
    }

    private var displayHost: String {
        if case let .redirected(_, targetHost) = loadState {
            return targetHost
        }
        return RemoteImagePolicy.displayHost(for: activeURLString)
    }

    private var httpsURL: URL? {
        RemoteImagePolicy.validatedHTTPSURL(activeURLString)
    }

    private var resolvedLoadedImage: UIImage? {
        decodedImage ?? RemoteImageMemoryCache.shared.image(for: urlString)
    }

    var body: some View {
        Group {
            if let image = resolvedLoadedImage {
                loadedImageView(image)
            } else if httpsURL == nil {
                blockedCard
            } else {
                tapToLoadButton
            }
        }
        .onChange(of: urlString) { _, newValue in
            resetState(for: newValue)
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            if loadState == .loading {
                loadState = .idle
            }
        }
    }

    private func loadedImageView(_ image: UIImage) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 480)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
            if !trimmedAlt.isEmpty {
                Text(trimmedAlt)
                    .font(DSFont.caption)
                    .foregroundStyle(Color.secondaryText)
            }
        }
    }

    private var tapToLoadButton: some View {
        let isLoading = (loadState == .loading)
        let isError = (loadState == .failed || loadState == .tooLarge)
        let actionText: String = switch loadState {
        case .loading:
            tr("remoteImageLoading")
        case .tooLarge:
            tr("remoteImageTooLarge")
        case .failed:
            tr("remoteImageLoadFailed")
        case let .redirected(_, targetHost):
            tr("remoteImageRedirectPrompt", ["host": targetHost])
        default:
            tr("remoteImageTapToLoad")
        }
        let iconName: String = switch loadState {
        case .failed, .tooLarge:
            "exclamationmark.triangle"
        case .redirected:
            "arrow.triangle.turn.up.right.diamond"
        default:
            "photo"
        }
        let subtitle: String = if case .redirected = loadState {
            actionText
        } else {
            displayHost.isEmpty ? actionText : "\(displayHost) · \(actionText)"
        }
        let cardShape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)

        return Button {
            startLoad()
        } label: {
            cardContent(
                iconName: iconName,
                isLoading: isLoading,
                subtitle: subtitle,
                isError: isError,
                cardShape: cardShape
            )
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityIdentifier("markdown.remoteImage.placeholder")
    }

    private var blockedCard: some View {
        let subtitle = displayHost.isEmpty
            ? tr("remoteImageHTTPSOnly")
            : "\(displayHost) · \(tr("remoteImageHTTPSOnly"))"
        let cardShape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)

        return cardContent(
            iconName: "lock.slash",
            isLoading: false,
            subtitle: subtitle,
            isError: false,
            cardShape: cardShape
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(displayTitle), \(subtitle)")
        .accessibilityIdentifier("markdown.remoteImage.blocked")
    }

    private func cardContent(
        iconName: String,
        isLoading: Bool,
        subtitle: String,
        isError: Bool,
        cardShape: RoundedRectangle
    ) -> some View {
        HStack(spacing: DSSpacing.sm) {
            Group {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: iconName)
                        .foregroundStyle(isError ? Color.errorText : Color.secondaryText)
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayTitle)
                    .font(DSFont.meta.weight(.medium))
                    .foregroundStyle(Color.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(subtitle)
                    .font(DSFont.caption)
                    .foregroundStyle(isError ? Color.errorText : Color.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, DSSpacing.sm + 2)
        .frame(maxWidth: 420, alignment: .leading)
        .background(isError ? Color.errorFill : Color.subtleFill, in: cardShape)
        .overlay(
            cardShape.stroke(
                isError ? Color.errorText.opacity(0.3) : Color.hairline,
                lineWidth: 0.75
            )
        )
        .contentShape(cardShape)
    }

    private func startLoad() {
        let targetURLString: String
        if case let .redirected(redirectURL, _) = loadState {
            targetURLString = redirectURL.absoluteString
            activeURLString = targetURLString
        } else {
            targetURLString = activeURLString
        }
        guard RemoteImagePolicy.validatedHTTPSURL(targetURLString) != nil,
              loadState != .loading else { return }

        loadTask?.cancel()
        loadState = .loading
        let scale = max(1, displayScale)
        let maxPixelSize = max(480, Int(ceil(640 * scale)))
        let originalURL = urlString

        loadTask = Task {
            let result = await RemoteImageLoader.shared.load(urlString: targetURLString)
            guard !Task.isCancelled else { return }
            switch result {
            case let .loaded(data):
                let cgImage = await Task.detached(priority: .userInitiated) {
                    RemoteImageDecoder.downsampleCGImage(data: data, maxPixelSize: maxPixelSize)
                }.value
                guard !Task.isCancelled else { return }
                if let cgImage {
                    let image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
                    RemoteImageMemoryCache.shared.store(image, for: originalURL)
                    RemoteImageMemoryCache.shared.store(image, for: targetURLString)
                    decodedImage = image
                    loadState = .loaded(data)
                } else {
                    decodedImage = nil
                    loadState = .failed
                }
            case let .redirected(redirectURL, redirectHost):
                decodedImage = nil
                loadState = .redirected(targetURL: redirectURL, targetHost: redirectHost)
            case .tooLarge:
                decodedImage = nil
                loadState = .tooLarge
            case .blockedNonHTTPS:
                decodedImage = nil
                loadState = .blockedNonHTTPS
            case .failed:
                decodedImage = nil
                loadState = .failed
            case .idle:
                decodedImage = nil
                loadState = .idle
            case .loading:
                break
            }
            loadTask = nil
        }
    }

    private func resetState(for newURL: String) {
        loadTask?.cancel()
        loadTask = nil
        activeURLString = newURL
        decodedImage = RemoteImageMemoryCache.shared.image(for: newURL)
        loadState = .idle
    }
}

// MARK: - Inline Text + Inline Math + Citations

private struct CitationPillAttribute: TextAttribute {}

/// Renders soft-blue citation capsules and gently reveals newly streamed trailing glyphs.
private struct MarkdownTextRenderer: TextRenderer, Animatable {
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
        allowNativeSelection: Bool = true
    ) {
        self.nodes = nodes
        self.fontSize = fontSize
        self.weight = weight
        self.style = style
        self.sources = sources
        self.isStreaming = isStreaming
        self.allowNativeSelection = allowNativeSelection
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
            if !isStreaming && allowNativeSelection {
                SelectableAttributedText(
                    attributedText: MarkdownAttributedBuilder.build(
                        nodes: nodes,
                        fontSize: fontSize,
                        weight: weight,
                        style: style,
                        sources: sources,
                        isDark: isDark,
                        renderedMath: renderedMath
                    ),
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

    private func buildText() -> Text {
        var segments: [Text] = []
        var buffer = AttributedString()
        var lastWasCitation = false

        func flushAttributed() {
            if !buffer.characters.isEmpty {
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
                var part = AttributedString(" \(code) ")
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

private func safeWebURL(_ raw: String) -> URL? {
    guard let url = URL(string: raw),
          let scheme = url.scheme?.lowercased(),
          scheme == "http" || scheme == "https",
          let host = url.host, !host.isEmpty else { return nil }
    return url
}

private func safeLinkURL(_ raw: String) -> URL? {
    guard let url = URL(string: raw),
          let scheme = url.scheme?.lowercased() else { return nil }
    if scheme == "http" || scheme == "https" {
        return url.host?.isEmpty == false ? url : nil
    }
    if scheme == "mailto" { return url }
    return nil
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
