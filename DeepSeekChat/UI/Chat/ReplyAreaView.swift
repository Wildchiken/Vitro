import SwiftUI

/// Thinking & tool step timeline (port of `chat-demo/src/components/messages/ReplyArea.tsx`):
/// unboxed inline collapsible thinking header above a slim 1px vertical timeline thread.
struct ReplyAreaView: View {
    var message: AssistantMessage
    var layout: ReplyLayout
    var streaming: Bool
    var hasResponse: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open: Bool
    @State private var userToggled = false

    init(message: AssistantMessage, layout: ReplyLayout, streaming: Bool, hasResponse: Bool) {
        self.message = message
        self.layout = layout
        self.streaming = streaming
        self.hasResponse = hasResponse
        _open = State(initialValue: !hasResponse)
    }

    var body: some View {
        if !layout.steps.isEmpty || (message.thinking == true && streaming) {
            let thinking = message.thinking == true || layout.steps.contains { if case .thinking = $0 { true } else { false } }
            let titleActive = streaming && !hasResponse
            // A reply that finished with only thinking was not stopped: title it like an answered one.
            let concluded = hasResponse || (!streaming && message.status == .done)
            Group {
                if thinking {
                    // System disclosure: chevron, expanded state and VoiceOver "collapsed/expanded" come from iOS.
                    DisclosureGroup(isExpanded: Binding(
                        get: { open },
                        set: { newValue in
                            userToggled = true
                            open = newValue
                        }
                    )) {
                        steps
                            .padding(.top, DSSpacing.sm)
                            .padding(.bottom, hasResponse ? DSSpacing.sm : 0)
                    } label: {
                        // One view for every state, so "Thinking" → "Searching" → "Thought for N s" is a blur swap.
                        TimelineView(.periodic(from: .now, by: titleActive ? 1 : 3600)) { context in
                            let title = ReplyLayoutBuilder.areaTitle(
                                layout, streaming: streaming, now: context.date, hasResponse: concluded
                            )
                            ZStack(alignment: .leading) {
                                titleText(title, active: titleActive)
                                    .id(title)
                                    .transition(reduceMotion ? .identity : .blurSwap)
                            }
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: title)
                        }
                    }
                    .disclosureGroupStyle(InlineDisclosureStyle())
                } else {
                    steps
                }
            }
            .animation(reduceMotion ? nil : DSMotion.quickSpring, value: open)
            .onChange(of: hasResponse) { _, newHasResponse in
                if newHasResponse && streaming && !userToggled && open {
                    withAnimation(reduceMotion ? nil : DSMotion.quickSpring) { open = false }
                }
            }
        }
    }

    private func titleText(_ title: String, active: Bool) -> some View {
        Text(title)
            .font(DSFont.meta)
            .foregroundStyle(Color.secondaryText)
            .pastelDrift(active)
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(layout.steps.enumerated()), id: \.element.id) { index, step in
                StepRow(
                    step: step,
                    message: message,
                    sources: layout.sources,
                    streaming: streaming,
                    isLast: index == layout.steps.count - 1
                )
            }
        }
    }
}

/// Disclosure with the chevron right after the label ("已思考 4 秒 ›") instead of at the far trailing edge,
/// which in a chat stream reads as a separate control. Expansion state still comes from `DisclosureGroup`.
struct InlineDisclosureStyle: DisclosureGroupStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                    configuration.isExpanded.toggle()
                }
            } label: {
                HStack(spacing: DSSpacing.xxs) {
                    configuration.label
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.secondaryText)
                        .rotationEffect(.degrees(configuration.isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -8)
            .accessibilityValue(tr(configuration.isExpanded ? "disclosureExpanded" : "disclosureCollapsed"))

            if configuration.isExpanded {
                configuration.content
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }
}

/// One timeline item: a 16pt left gutter (dot or DSIcon + slim connecting thread) and the content.
private struct StepRow: View {
    var step: ReplyStep
    var message: AssistantMessage
    var sources: [Source]
    var streaming: Bool
    var isLast: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.windowSession) private var windowSession
    @State private var pulsing = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            gutter
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, isLast ? 0 : 12)
        }
        .padding(.top, 2)
    }

    private var isDotStep: Bool {
        switch step {
        case .thinking, .preamble: true
        default: false
        }
    }

    private var gutter: some View {
        VStack(spacing: 4) {
            Group {
                if isDotStep {
                    Circle()
                        .fill(dotActive ? Color.brand : Color.hairline)
                        .frame(width: 5, height: 5)
                        .scaleEffect(dotActive && pulsing ? 1.35 : 1)
                        .opacity(dotActive && pulsing ? 0.55 : 1)
                        .frame(width: 16, height: 18)
                        .onAppear {
                            guard dotActive, !reduceMotion else { return }
                            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                                pulsing = true
                            }
                        }
                        .onChange(of: dotActive) { _, active in
                            if active && !reduceMotion {
                                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                                    pulsing = true
                                }
                            } else {
                                pulsing = false
                            }
                        }
                } else {
                    DSIconView(icon: icon, size: 14)
                        .foregroundStyle(failed ? Color.errorText.opacity(0.85) : Color.secondaryText)
                        .frame(width: 16, height: 18)
                }
            }
            if !isLast {
                Rectangle()
                    .fill(Color.hairline)
                    .frame(width: 1.5)
                    .frame(maxHeight: .infinity)
            }
        }
        .frame(width: 16)
    }

    private var dotActive: Bool {
        guard streaming, case let .thinking(_, blocks) = step, let last = blocks.last else { return false }
        return last.startedAt != nil && last.endedAt == nil
    }

    private var failed: Bool {
        switch step {
        case let .search(s): s.status == .failed
        case let .open(_, pages): pages.allSatisfy { $0.status == .failed }
        case let .find(_, patterns): patterns.allSatisfy { $0.status == .failed }
        default: false
        }
    }

    private var icon: DSIcon {
        switch step {
        case .search: failed ? .searchWarning : .search
        case .open, .find: failed ? .browseWarning : .browse
        case .readLink: .link
        default: .think
        }
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case let .thinking(_, blocks):
            MarkdownView(blocks.map(\.thinking).joined(), style: .thinking, isStreaming: dotActive)
        case let .preamble(_, markdown):
            MarkdownView(markdown, style: .thinking, isStreaming: streaming && isLast, sources: sources) { source in
                windowSession.router.sources = SourcesPayload(title: tr("sources"), sources: [source], focused: source)
            }
        case let .search(search):
            SearchStepRow(step: search, message: message, streaming: streaming)
        case let .open(_, pages):
            OpenStepRow(pages: pages, sources: sources)
        case let .find(_, patterns):
            FindStepRow(patterns: patterns)
        case let .readLink(_, links):
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("readingLink"))
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryText)
                    .pastelDrift(true)
                FlowLayout(spacing: 10) {
                    ForEach(links) { PageChip(page: $0) }
                }
            }
        }
    }
}

/// Search status line: calm in-progress queries and settled "已搜索" label (results live in the bottom capsule).
private struct SearchStepRow: View {
    var step: SearchStep
    var message: AssistantMessage
    var streaming: Bool
    @Environment(\.citationFlightOrigin) private var citationFlight

    var body: some View {
        let count = step.results.count
        let failed = step.status == .failed
        let interrupted = failed && !streaming && message.status == .stopped
        Group {
            if step.status == .wip {
                if step.queries.isEmpty {
                    Text(tr(step.kind.isImageSearch ? "imageSearching" : "messageSearching"))
                        .pastelDrift(true)
                } else {
                    TimelineView(.periodic(from: .now, by: 2)) { context in
                        let index = Int(context.date.timeIntervalSinceReferenceDate / 2) % step.queries.count
                        HStack(spacing: 4) {
                            Text(tr("toolSearchIntro"))
                            Text(step.queries[index])
                                .foregroundStyle(Color.primaryText)
                                .lineLimit(1)
                                .id(index)
                                .transition(.blurSwap)
                        }
                        .animation(.snappy, value: index)
                    }
                }
            } else if interrupted {
                Text(tr("searchStopped"))
            } else if failed {
                Text(tr("toolSearchFail"))
            } else if count == 0 {
                Text(tr(step.kind.isDeepSearch ? "toolSearchNoResult" : "messageSearchNoResult"))
            } else if step.kind.isImageSearch {
                Text(tr("imageSearched"))
            } else {
                HStack(spacing: 6) {
                    Text(tr("searchCompleted"))
                    // Citation favicons in the answer fly out from here.
                    SiteThumbnails(sources: step.results, size: 14)
                        .onGeometryChange(for: CGPoint.self) { proxy in
                            let frame = proxy.frame(in: .named(CitationFlightOrigin.space))
                            return CGPoint(x: frame.midX, y: frame.midY)
                        } action: { point in
                            citationFlight?.point = point
                        }
                        .onDisappear { citationFlight?.point = nil }
                }
            }
        }
        .font(.footnote)
        .foregroundStyle(Color.secondaryText)
        .frame(minHeight: 18)
    }
}

/// Pages opened during search-while-thinking: "浏览 N 个页面" + inline dotted-underline page links.
private struct OpenStepRow: View {
    var pages: [PageItem]
    var sources: [Source]
    @Environment(\.windowSession) private var windowSession

    var body: some View {
        if pages.allSatisfy({ $0.status == .failed }) {
            Text(tr("toolOpenFail")).font(.footnote).foregroundStyle(Color.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr(pages.count == 1 ? "toolOpenOneIntro" : "toolOpensIntro", ["count": String(pages.count)]))
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryText)
                FlowLayout(spacing: 12) {
                    ForEach(pages.prefix(5)) { PageChip(page: $0) }
                    if pages.count > 5 {
                        Button(tr("toolOpenViewAll")) {
                            let urls = Set(pages.map(\.url))
                            windowSession.router.sources = SourcesPayload(
                                title: tr("searchResult"),
                                sources: sources.filter { urls.contains($0.url) }
                            )
                        }
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(Color.brandText)
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

/// Find-in-page keywords.
private struct FindStepRow: View {
    var patterns: [FindPattern]

    var body: some View {
        if patterns.allSatisfy({ $0.status == .failed }) {
            Text(tr("toolFindFail")).font(.footnote).foregroundStyle(Color.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(tr("toolFindIntro")).font(.footnote).foregroundStyle(Color.secondaryText)
                FlowLayout(spacing: 6) {
                    ForEach(patterns) { item in
                        HStack(spacing: 4) {
                            switch item.status {
                            case .done:
                                DSIconView(icon: .checkedSmall, size: 11, weight: .semibold)
                                    .foregroundStyle(Color.successText)
                            case .failed:
                                DSIconView(icon: .closeSmall, size: 11)
                                    .foregroundStyle(Color.errorText)
                            case .wip:
                                EmptyView()
                            }
                            Text(item.pattern).lineLimit(1)
                        }
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .overlay(Capsule().stroke(Color.hairline, lineWidth: 1))
                        .opacity(item.status == .failed ? 0.6 : 1)
                    }
                }
            }
        }
    }
}

/// Inline dotted-underline editorial page link (`ReplyArea.module.css`).
private struct PageChip: View {
    var page: PageItem
    @Environment(\.openURL) private var openURL

    var body: some View {
        let failed = page.status == .failed
        Button {
            if !failed, let url = URL(string: page.url), ["http", "https"].contains(url.scheme ?? "") {
                openURL(url)
            }
        } label: {
            HStack(spacing: 3) {
                Text(page.title.isEmpty ? page.url : page.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .strikethrough(failed)
                if !failed {
                    DSIconView(icon: .arrowUpRight, size: 11)
                }
            }
            .font(.footnote)
            .foregroundStyle(failed ? Color.tertiaryText : Color.secondaryText)
            .padding(.bottom, 2)
            .overlay(alignment: .bottom) {
                if !failed {
                    GeometryReader { proxy in
                        Path { path in
                            path.move(to: CGPoint(x: 0, y: 0.5))
                            path.addLine(to: CGPoint(x: proxy.size.width, y: 0.5))
                        }
                        .stroke(Color.hairline, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                    }
                    .frame(height: 1)
                }
            }
            .frame(maxWidth: 230, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(failed)
    }
}

/// Wrapping layout for inline links and keyword tags.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, width: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                y += rowHeight + spacing
                x = 0
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            width = max(width, x - spacing)
        }
        return CGSize(width: min(width, maxWidth), height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += rowHeight + spacing
                x = bounds.minX
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

#if DEBUG
#Preview("ReplyArea · Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    let message = PreviewFixtures.sampleAssistantFinished
    ScrollView {
        ReplyAreaView(
            message: message,
            layout: ReplyLayoutBuilder.build(message, streaming: false),
            streaming: false,
            hasResponse: true
        )
        .padding(DSSpacing.lg)
    }
    .background(Color.chatBackground)
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .preferredColorScheme(.light)
}

#Preview("ReplyArea · Streaming Dark EN AX3") {
    let container = AppContainer.preview(locale: .enUS, theme: .dark)
    let message = PreviewFixtures.sampleAssistantStreaming
    ScrollView {
        ReplyAreaView(
            message: message,
            layout: ReplyLayoutBuilder.build(message, streaming: true),
            streaming: true,
            hasResponse: false
        )
        .padding(DSSpacing.lg)
    }
    .background(Color.chatBackground)
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.enUS.foundationLocale)
    .environment(\.dynamicTypeSize, .accessibility3)
    .preferredColorScheme(.dark)
}
#endif
