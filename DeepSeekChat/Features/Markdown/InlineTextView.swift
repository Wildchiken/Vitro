import SwiftUI
import UIKit

// MARK: - Inline Text + Inline Math + Citations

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
    @Environment(\.streamPacer) private var sharedPacer
    @State private var renderedMath: [MathRenderKey: MathSnapshot] = [:]
    /// Created while streaming: this text is revealed unit by unit until its last sentence settles.
    @State private var reveals: Bool
    @State private var revealFinished = false
    @State private var schedule = RevealSchedule()
    @State private var localPacer = StreamPacer()
    @Environment(\.citationFlightOrigin) private var flightOrigin
    @Environment(\.readAlong) private var readAlong
    /// Tint clocks while the reply is read aloud.
    @State private var readClocks: [RevealClock] = []
    /// Drawn for read-along from when reading starts until the last sentence has wiped back to ink.
    @State private var followsReading = false
    /// This view's top-left in the reply's coordinate space, to aim citation flights.
    @State private var originInReply: CGPoint?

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
        _reveals = State(initialValue: isStreaming)
    }

    private var isDark: Bool { colorScheme == .dark }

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

    /// Sources cited in this paragraph, whose favicons the chips show.
    private var citedSources: [Source] {
        var indexes: [Int] = []
        func collect(_ list: [MarkdownInline]) {
            for node in list {
                switch node {
                case let .citation(index):
                    if !indexes.contains(index) { indexes.append(index) }
                case let .emphasis(children), let .strong(children), let .strikethrough(children):
                    collect(children)
                case let .link(_, _, children):
                    collect(children)
                default:
                    break
                }
            }
        }
        collect(nodes)
        return indexes.compactMap { index in sources.first { $0.index == index } }
    }

    private var renderSignature: Int {
        var hasher = Hasher()
        hasher.combine(nodes)
        // A favicon that arrives later redraws its chip.
        for source in citedSources { hasher.combine(FaviconCache.shared.image(for: source) != nil) }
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
            } else if revealing {
                revealText()
            } else if followsReading && !isStreaming {
                readAlongText()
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
                buildText(reveal: false).text
                    .lineSpacing(style.lineSpacing)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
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
            .onChange(of: readAlong, initial: true) { _, focus in
                // Only the paragraph being read leaves the selectable text view.
                guard !followsReading, style != .thinking, let key = focus?.key else { return }
                if RevealSchedule.containsSentence(buildText(reveal: true).units, matching: key) {
                    followsReading = true
                }
            }
            .task(id: citedSources.map(\.url)) {
                for source in citedSources {
                    if Task.isCancelled { break }
                    await FaviconCache.shared.load(for: source)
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

    /// The paragraph as one `Text`. With `reveal`, every word (or pair of CJK characters), inline code,
    /// formula and citation is its own run tagged with its unit index, for `StreamRevealRenderer`.
    private func buildText(reveal: Bool) -> (
        text: Text, units: [RevealUnit], chips: [Int: CitationChipArt], formulas: [Int: MathSnapshot]
    ) {
        var segments: [Text] = []
        var buffer = AttributedString()
        var lastWasCitation = false
        var units: [RevealUnit] = []
        var chips: [Int: CitationChipArt] = [:]
        var formulas: [Int: MathSnapshot] = [:]
        /// Last character of text emitted so far, so a citation right after a full stop closes the sentence.
        var lastTextCharacter: Character?

        func flushAttributed() {
            if !buffer.characters.isEmpty {
                FindHighlight.mark(findHighlight, in: &buffer)
                segments.append(Text(buffer))
                buffer = AttributedString()
            }
        }

        /// Adds a part as its own reveal unit.
        func emit(_ part: Text, _ unit: RevealUnit) {
            flushAttributed()
            segments.append(part.customAttribute(RevealUnitAttribute(index: units.count)))
            units.append(unit)
        }

        func appendText(_ str: String, italic: Bool, bold: Bool, strike: Bool, linkURL: URL?) {
            guard reveal else {
                buffer.append(styledString(str, italic: italic, bold: bold, strike: strike, linkURL: linkURL))
                return
            }
            for piece in RevealSegmenter.units(str) {
                let part = styledString(String(piece), italic: italic, bold: bold, strike: strike, linkURL: linkURL)
                emit(Text(part), RevealSegmenter.describe(piece))
            }
            if let last = str.last(where: { !$0.isWhitespace }) { lastTextCharacter = last }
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
                appendText(str, italic: italic, bold: bold, strike: strike, linkURL: linkURL)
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
                if reveal {
                    emit(Text(part), RevealUnit(characters: code.count, endsSentence: false, isComplete: true, text: code))
                } else {
                    buffer.append(part)
                }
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
                    appendText(alt, italic: italic, bold: bold, strike: strike, linkURL: linkURL)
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
                    if reveal {
                        emit(Text(part), RevealUnit(characters: tex.count, endsSentence: false, isComplete: true, text: tex))
                    } else {
                        buffer.append(part)
                    }
                } else {
                    let snap = renderedMath[key]
                        ?? MathSnapshotStore.shared.cachedSnapshot(for: key)
                        ?? MathSnapshotStore.placeholderSnapshot(for: key)
                    if reveal {
                        // `Text` makes a line taller by an image's baseline offset, which the selectable text
                        // view does not. Hold only the part above the baseline; the renderer draws the formula.
                        let id = formulas.count
                        formulas[id] = snap
                        let holder = Text(Image(uiImage: FormulaPlaceholder.image(
                            width: snap.size.width, height: snap.size.height + snap.baselineOffset
                        ))).customAttribute(InlineFormulaAttribute(id: id))
                        emit(holder, RevealUnit(characters: 4, endsSentence: false, isComplete: true, text: tex))
                    } else {
                        let image = Text(Image(uiImage: snap.image)).baselineOffset(snap.baselineOffset)
                        flushAttributed()
                        segments.append(image)
                    }
                }
                lastWasCitation = false
            case let .citation(index):
                // Unknown citation indices render nothing.
                guard let source = sources.first(where: { $0.index == index }) else { return }
                flushAttributed()
                // Clear non-breaking visual breathing room after text or inline math so capsules never collide or strand on a new line.
                if !segments.isEmpty {
                    let gap = lastWasCitation ? "\u{2060}\u{00A0}\u{2060}" : "\u{2060}\u{202F}\u{2060}"
                    segments.append(Text(gap))
                }
                let art = CitationChipArtist.shared.art(for: source, fontSize: fontSize, isDark: isDark)
                chips[index] = art
                let chip = Text(Image(uiImage: art.full))
                    .baselineOffset(art.baselineOffset)
                    .customAttribute(CitationChipAttribute(index: index))
                if reveal {
                    let closes = lastWasCitation || lastTextCharacter.map { ".。！？!?…".contains($0) } == true
                    emit(chip, RevealUnit(
                        characters: 1, endsSentence: closes, isComplete: true, lifetime: CitationChipTiming.total
                    ))
                } else {
                    segments.append(chip)
                }
                segments.append(Text("\u{2060}"))
                lastWasCitation = true
            }
        }

        for node in nodes {
            append(node, italic: false, bold: false, strike: false, linkURL: nil)
        }
        flushAttributed()

        if segments.isEmpty { return (Text(""), units, chips, formulas) }
        let text = segments.dropFirst().reduce(segments[0]) { acc, part in
            Text("\(acc)\(part)")
        }
        return (text, units, chips, formulas)
    }

    // MARK: Streaming reveal

    private var revealing: Bool {
        reveals && !revealFinished && !reduceMotion
    }

    @ViewBuilder
    private func revealText() -> some View {
        let built = buildText(reveal: true)
        let clocks = schedule.clocks
        let tinted = style != .thinking
        let palette = StreamRevealRenderer.palette(isDark: isDark)
        let flightStart = citationFlightStart(hasChips: !built.chips.isEmpty)
        TimelineView(.animation) { context in
            built.text
                .lineSpacing(style.lineSpacing)
                .textRenderer(StreamRevealRenderer(
                    clocks: clocks,
                    now: context.date.timeIntervalSinceReferenceDate,
                    tinted: tinted,
                    palette: palette,
                    chips: built.chips,
                    formulas: built.formulas,
                    flightStart: flightStart
                ))
                .fixedSize(horizontal: false, vertical: true)
        }
        .onGeometryChange(for: CGPoint.self) { proxy in
            proxy.frame(in: .named(CitationFlightOrigin.space)).origin
        } action: { origin in
            originInReply = origin
        }
        .onChange(of: built.units, initial: true) { _, units in
            syncReveal(units)
        }
        .onChange(of: isStreaming) { _, _ in
            syncReveal(built.units)
        }
        .task(id: isStreaming ? nil : schedule.finishedAt) {
            // Once the last sentence has settled, hand over to the selectable text view.
            guard !isStreaming, let end = schedule.finishedAt else { return }
            let wait = end - Date.timeIntervalSinceReferenceDate
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled { revealFinished = true }
        }
    }

    /// Where citation favicons start, in this view's coordinates; nil flies them a short way from just above.
    private func citationFlightStart(hasChips: Bool) -> CGPoint? {
        guard hasChips, let flightOrigin, let originInReply else { return nil }
        let origin = flightOrigin.point ?? CitationFlightOrigin.fallback
        return CGPoint(x: origin.x - originInReply.x, y: origin.y - originInReply.y)
    }

    // MARK: Read-along

    @ViewBuilder
    private func readAlongText() -> some View {
        let built = buildText(reveal: true)
        let clocks = readClocks
        let palette = StreamRevealRenderer.palette(isDark: isDark)
        // Done once no sentence here is lit and the last wipe has finished.
        let lit = readClocks.contains { $0.settle == .infinity }
        let done = lit ? nil : (readClocks.map(\.settledAt).filter(\.isFinite).max() ?? 0)
        TimelineView(.animation) { context in
            built.text
                .lineSpacing(style.lineSpacing)
                .textRenderer(StreamRevealRenderer(
                    clocks: clocks,
                    now: context.date.timeIntervalSinceReferenceDate,
                    tinted: true,
                    palette: palette,
                    chips: built.chips,
                    formulas: built.formulas,
                    flightStart: nil
                ))
                .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: readAlong, initial: true) { _, focus in
            readClocks = RevealSchedule.readAlong(
                built.units, key: focus?.key, previous: readClocks, now: Date.timeIntervalSinceReferenceDate
            )
        }
        .task(id: done) {
            // Reading has moved on or stopped: once the last lit sentence has wiped back, return to the selectable text.
            guard let done else { return }
            let wait = done - Date.timeIntervalSinceReferenceDate
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled {
                readClocks = []
                followsReading = false
            }
        }
    }

    private func syncReveal(_ units: [RevealUnit]) {
        schedule.sync(
            units,
            streaming: isStreaming,
            pacer: sharedPacer ?? localPacer,
            now: Date.timeIntervalSinceReferenceDate
        )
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
