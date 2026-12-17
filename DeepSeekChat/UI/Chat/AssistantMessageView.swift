import SwiftUI

// MARK: - Assistant message

struct AssistantMessageView: View, Equatable {
    var sessionId: String
    var message: AssistantMessage
    var isLast: Bool
    var streaming: Bool
    var busy: Bool
    var versions: MessageVersions?

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    /// Where citation favicons take off: the search step's sources, shared with the answer text.
    @State private var citationFlight = CitationFlightOrigin()
    /// Paces the answer's reveal; the action bar waits for it after the stream ends.
    @State private var revealPacer = StreamPacer()
    @State private var showInfo = false
    @State private var isHovering = false

    private static let topUpURL = URL(string: "https://platform.deepseek.com/top_up")!

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.isLast == rhs.isLast && lhs.streaming == rhs.streaming
            && lhs.busy == rhs.busy && lhs.versions == rhs.versions && lhs.sessionId == rhs.sessionId
    }

    private var modelChoices: [String] {
        var result = AppSettings.presetModels
        for item in container.settings.availableModels where !result.contains(item) {
            result.append(item)
        }
        let current = container.chatStore.resolvedModel(for: sessionId)
        if !result.contains(current) {
            result.append(current)
        }
        return result
    }

    var body: some View {
        let layout = ReplyLayoutBuilder.build(message, streaming: streaming)
        let notice = streaming ? nil : ReplyNotice.describe(message)
        // Safety refusal: streamed thinking/answer are discarded per protocol; only the template shows.
        let refused = message.stopReason == .refusal
        let answer = refused ? nil : layout.answer
        let responseText = [answer?.text, notice?.presentation == .response ? notice?.text : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
        let copyText = responseText.isEmpty ? (notice?.text ?? "") : responseText
        let hasActiveWork = layout.steps.contains { step in
            switch step {
            case let .thinking(_, blocks):
                return blocks.last.map { $0.startedAt != nil && $0.endedAt == nil } ?? false
            case let .search(s):
                return s.status == .wip
            case let .open(_, pages):
                return pages.contains { $0.status == .wip }
            case let .find(_, patterns):
                return patterns.contains { $0.status == .wip }
            case let .readLink(_, links):
                return links.contains { $0.status == .wip }
            case .preamble:
                return false
            }
        }
        let waiting = streaming && answer == nil && !hasActiveWork && (!layout.steps.isEmpty || message.thinking != true)
        let contextResponseText = refused ? "" : responseText
        let editActions = assistantEditActions(
            copyText: copyText,
            responseText: contextResponseText,
            refused: refused
        )

        return VStack(alignment: .leading, spacing: DSSpacing.md) {
            if !refused {
                ReplyAreaView(message: message, layout: layout, streaming: streaming, hasResponse: !responseText.isEmpty)
            }
            if let answer {
                MarkdownView(
                    answer.markdown, style: .body, isStreaming: streaming, sources: layout.sources,
                    scrollMessageId: message.id
                ) { source in
                    windowSession.router.sources = SourcesPayload(title: tr("sources"), sources: [source], focused: source)
                }
                .environment(\.messageEditMenuActions, editActions)
                // While this reply is read aloud, the sentence being spoken is tinted in the text.
                .environment(
                    \.readAlong,
                    container.readAloud.messageId == message.id ? ReadAlongFocus(key: container.readAloud.spokenKey) : nil
                )
            }
            if waiting {
                TypingIndicator()
                    .padding(.vertical, 6)
            }
            if let notice {
                noticeView(notice)
                    .environment(\.messageEditMenuActions, editActions)
            }
            if !streaming && message.interruptedByBackground == true {
                interruptedBanner
            }
            // Laid out (hidden) while streaming, so the end of a reply does not push the list down and the
            // buttons can come in one after another.
            if windowSession.router.messageSelection?.sessionId != sessionId {
                actionBar(
                    copyText: copyText,
                    responseText: contextResponseText,
                    refused: refused,
                    searchResults: refused ? [] : layout.searchResults,
                    shown: !streaming
                )
                .allowsHitTesting(!streaming)
                .accessibilityHidden(streaming)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .coordinateSpace(.named(CitationFlightOrigin.space))
        .environment(\.citationFlightOrigin, citationFlight)
        .environment(\.streamPacer, revealPacer)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                isHovering = hovering
            }
        }
        .sheet(isPresented: $showInfo) {
            MessageInfoSheet(message: message)
                .presentationDetents([.medium])
                .presentationDragIndicator(.visible)
        }
    }

    private func assistantEditActions(copyText: String, responseText: String, refused: Bool) -> MessageEditMenuActions {
        guard !streaming else { return MessageEditMenuActions() }
        var actions = MessageEditMenuActions()
        let text = copyText.trimmingCharacters(in: .whitespacesAndNewlines)
        // The long image goes first: it is what people look for, and the menu bar's first page holds only a few.
        actions.message.append(MessageMenuItems.longImageItem(
            sessionId: sessionId, messageId: message.id, windowSession: windowSession
        ))
        if !copyText.isEmpty {
            actions.message.append(MessageMenuItem(title: tr("copyFullReply"), systemImage: "doc.on.doc") {
                UIPasteboard.general.string = copyText
                windowSession.toast.show(tr("copied"), style: .success)
            })
        }
        if !text.isEmpty {
            actions.message.append(MessageMenuItems.shareItem(text: text))
            actions.message.append(MessageMenuItems.quoteItem(
                text: text, sessionId: sessionId, container: container, windowSession: windowSession
            ))
        }
        if !responseText.isEmpty {
            let reading = container.readAloud.messageId == message.id
            actions.reply.append(MessageMenuItem(
                title: tr(reading ? "ttsStop" : "ttsPlay"),
                systemImage: reading ? "stop.circle" : "speaker.wave.2"
            ) {
                container.readAloud.toggle(messageId: message.id, text: responseText)
            })
        }
        if !refused && !busy {
            actions.reply.append(MessageMenuItem(title: tr("regenerate"), systemImage: "arrow.clockwise") {
                guard windowSession.router.ensureAPIKey() else { return }
                container.chatStore.regenerate(sessionId, messageId: message.id)
            })
        }
        return actions
    }

    private var interruptedBanner: some View {
        let canContinue = isLast && ReplyLogic.canContinue(message)
        return NoticeCard(icon: .warning, text: tr("replyBackgroundInterrupted")) {
            Button(tr(canContinue ? "continueGenerating" : "regenerate")) {
                guard windowSession.router.ensureAPIKey() else { return }
                container.readAloud.stop()
                if canContinue {
                    container.chatStore.continueReply(sessionId, messageId: message.id)
                } else {
                    container.chatStore.regenerate(sessionId, messageId: message.id)
                }
            }
            .disabled(busy)
            .accessibilityIdentifier("assistant.continueInterruptedButton")
        }
    }

    @ViewBuilder
    private func noticeView(_ notice: ReplyNotice) -> some View {
        if notice.presentation == .response {
            MarkdownView(notice.text, style: .body)
        } else {
            let isUpload = message.error?.kind == .upload
            let canRetry = isUpload ? message.error?.retryable == true : notice.action == nil
            NoticeCard(icon: .error, text: notice.text) {
                switch notice.action {
                case .apiKey:
                    Button(tr("changeApiKey")) { windowSession.router.openSettings(.accountAndAPI) }
                case .topUp:
                    Button(tr("topUp")) { openURL(Self.topUpURL) }
                case nil:
                    EmptyView()
                }
                if canRetry {
                    Button(tr("retry")) {
                        guard windowSession.router.ensureAPIKey() else { return }
                        if isUpload {
                            container.chatStore.retryUpload(sessionId, messageId: message.id)
                        } else {
                            container.chatStore.regenerate(sessionId, messageId: message.id)
                        }
                    }
                    .disabled(busy)
                }
            }
        }
    }

    @ViewBuilder
    private func retryWithAnotherModelItems() -> some View {
        ForEach(modelChoices, id: \.self) { id in
            let info = AppSettings.modelDisplayInfo(for: id)
            Button {
                guard windowSession.router.ensureAPIKey() else { return }
                container.chatStore.regenerate(sessionId, messageId: message.id, overrideModel: id)
            } label: {
                Label(tr("retryWithModel", ["model": info.name]), systemImage: "sparkles")
            }
        }
    }

    /// Sources pill and inline "continue" button at the end of the reply footer. `compact` shows only the
    /// site icons and the count, for narrow widths.
    @ViewBuilder
    private func footerPills(searchResults: [Source], showInlineContinue: Bool, compact: Bool) -> some View {
        if !searchResults.isEmpty || showInlineContinue {
            HStack(spacing: DSSpacing.sm) {
                if !searchResults.isEmpty {
                    Button {
                        windowSession.router.sources = SourcesPayload(title: tr("searchResult"), sources: searchResults)
                    } label: {
                        HStack(spacing: 6) {
                            SiteThumbnails(sources: searchResults, size: 15)
                            Text(compact
                                 ? String(searchResults.count)
                                 : tr(searchResults.count == 1 ? "messageSearchSummary" : "messageSearchSummaries",
                                      ["count": String(searchResults.count)]))
                                .font(DSFont.caption)
                                .foregroundStyle(Color.secondaryText)
                                .lineLimit(1)
                            DSIconView(icon: .chevronRight, relativeTo: .caption2, size: 9.5, weight: .semibold)
                                .foregroundStyle(Color.tertiaryText)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, DSSpacing.sm + 2)
                        .padding(.vertical, DSSpacing.xxs)
                        .background(Color.subtleFill, in: Capsule())
                        .frame(minHeight: 32)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(TactileScaleButtonStyle(scale: 0.97))
                    .accessibilityIdentifier("assistant.sources.\(message.id)")
                }
                if showInlineContinue {
                    Button {
                        guard windowSession.router.ensureAPIKey() else { return }
                        container.readAloud.stop()
                        container.chatStore.continueReply(sessionId, messageId: message.id)
                    } label: {
                        Text(tr("continueGenerating"))
                            .font(DSFont.meta.weight(.medium))
                            .foregroundStyle(Color.primaryText)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 6)
                            .background(Color.chatBackground, in: Capsule())
                            .overlay(Capsule().stroke(Color.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private func actionBar(copyText: String, responseText: String, refused: Bool, searchResults: [Source], shown: Bool) -> some View {
        let hasDetails = message.model != nil || message.usage != nil
        let showFullControls = isLast || isHovering
        let showInlineContinue = isLast && ReplyLogic.canContinue(message) && message.interruptedByBackground != true
        let hasTrailingPills = !searchResults.isEmpty || showInlineContinue
        let isAccessibilitySize = dynamicTypeSize >= .accessibility1
        // After a stream ends, the words already received are still appearing: come in once they have.
        let lead = shown ? min(2, revealPacer.remaining(at: Date.timeIntervalSinceReferenceDate)) : 0

        // Only the latest reply keeps its actions on screen; earlier replies get the same
        // copy / read aloud / regenerate items from the long-press text menu (design spec).
        let leadingButtons = HStack(spacing: isAccessibilitySize ? -2 : -10) {
            if showFullControls {
                if !copyText.isEmpty {
                    CopyActionButton(text: copyText)
                        .staggerIn(0, shown: shown, after: lead)
                }
                if !responseText.isEmpty {
                    ReadAloudActionButton(messageId: message.id, text: responseText)
                        .staggerIn(1, shown: shown, after: lead)
                }
                MessageActionButton(icon: .refresh, label: tr("regenerate"), disabled: busy || refused) {
                    guard windowSession.router.ensureAPIKey() else { return }
                    container.chatStore.regenerate(sessionId, messageId: message.id)
                }
                .contextMenu {
                    if !busy && !refused {
                        retryWithAnotherModelItems()
                    }
                }
                .staggerIn(2, shown: shown, after: lead)
            Menu {
                if !copyText.isEmpty {
                    Button {
                        UIPasteboard.general.string = copyText
                        windowSession.toast.show(tr("copied"), style: .success)
                    } label: {
                        Label(tr("copyFullReply"), systemImage: "doc.on.doc")
                    }
                }
                if !responseText.isEmpty {
                    let reading = container.readAloud.messageId == message.id
                    Button {
                        container.readAloud.toggle(messageId: message.id, text: responseText)
                    } label: {
                        Label(tr(reading ? "ttsStop" : "ttsPlay"), systemImage: reading ? "stop.circle" : "speaker.wave.2")
                    }
                }
                if !refused {
                    Button {
                        guard windowSession.router.ensureAPIKey() else { return }
                        container.chatStore.regenerate(sessionId, messageId: message.id)
                    } label: {
                        Label(tr("regenerate"), systemImage: "arrow.clockwise")
                    }
                    .disabled(busy)
                }
                if !refused && !busy {
                    Menu {
                        retryWithAnotherModelItems()
                    } label: {
                        Label(tr("retryWithAnotherModel"), systemImage: "sparkles")
                    }
                }
                if !copyText.isEmpty {
                    ShareLink(item: copyText) {
                        Label(tr("share"), systemImage: "square.and.arrow.up")
                    }
                }
                if hasDetails {
                    Divider()
                    Button {
                        showInfo = true
                    } label: {
                        Label(tr("messageInfo"), systemImage: "info.circle")
                    }
                }
            } label: {
                DSIconView(icon: .ellipsis, relativeTo: .body, size: 15, weight: .regular)
                    .foregroundStyle(Color.secondaryText)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .tint(nil)
            .buttonStyle(TactileScaleButtonStyle(scale: 0.90))
            .hoverEffect(.highlight)
            .accessibilityLabel(tr("moreActions"))
            .accessibilityIdentifier("assistant.moreMenu.\(message.id)")
            .staggerIn(3, shown: shown, after: lead)
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.leading, isAccessibilitySize ? -6 : -14)
        .padding(.vertical, -5)

        let switcher = BranchSwitcher(versions: versions, disabled: busy) { id in
            container.chatStore.selectVersion(sessionId, messageId: id)
        }
        .fixedSize()
        .staggerIn(5, shown: shown, after: lead)
        .padding(.vertical, -5)
        let hasSwitcher = (versions?.count ?? 0) > 1

        let trailingPills = footerPills(searchResults: searchResults, showInlineContinue: showInlineContinue, compact: false)
            .staggerIn(4, shown: shown, after: lead)
        let compactPills = footerPills(searchResults: searchResults, showInlineContinue: showInlineContinue, compact: true)
            .staggerIn(4, shown: shown, after: lead)

        Group {
            if showFullControls || hasTrailingPills || hasSwitcher {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DSSpacing.sm) {
                        leadingButtons
                        Spacer(minLength: DSSpacing.xxs)
                        trailingPills
                        if hasSwitcher { switcher }
                    }
                    // Narrow screens: the sources pill shrinks to icons + count so the footer stays one row.
                    HStack(spacing: DSSpacing.sm) {
                        leadingButtons
                        Spacer(minLength: DSSpacing.xxs)
                        compactPills
                        if hasSwitcher { switcher }
                    }
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        leadingButtons
                        HStack(spacing: DSSpacing.sm) {
                            trailingPills
                            Spacer(minLength: 0)
                            if hasSwitcher { switcher }
                        }
                    }
                }
            }
        }
        // Icons scale with body text; past accessibility1 they would outgrow their 44 pt targets and overlap.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: showFullControls)
    }
}

/// Observes `readAloud` state locally so toggling playback only invalidates this button, not every assistant row.
struct ReadAloudActionButton: View {
    var messageId: String
    var text: String

    @Environment(\.appContainer) private var container

    var body: some View {
        let readAloud = container.readAloud
        let reading = readAloud.messageId == messageId
        Button {
            readAloud.toggle(messageId: messageId, text: text)
        } label: {
            Group {
                if reading && (readAloud.status == .playing || readAloud.status == .paused) {
                    ReadingBarsView(mode: readAloud.status)
                } else if reading {
                    ReadingBarsView(mode: .loading)
                } else {
                    DSIconView(icon: .speaker, relativeTo: .body, size: 15, weight: .regular)
                        .foregroundStyle(Color.secondaryText)
                }
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactileScaleButtonStyle(scale: 0.90))
        .hoverEffect(.highlight)
        .accessibilityLabel(tr(reading ? (readAloud.status == .paused ? "ttsResume" : "ttsStop") : "ttsPlay"))
    }
}

struct MessageInfoSheet: View {
    var message: AssistantMessage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let model = message.model, !model.isEmpty {
                    LabeledContent(tr("modelLabel"), value: model)
                }
                if let usage = message.usage {
                    LabeledContent(tr("tokensInput"), value: "\(usage.inputTokens)")
                    if usage.cacheReadInputTokens > 0 {
                        LabeledContent(tr("tokensCached"), value: "\(usage.cacheReadInputTokens)")
                    }
                    LabeledContent(tr("tokensOutput"), value: "\(usage.outputTokens)")
                    if let safetyTokens = usage.outputTokensDetails?.safetyTokens, safetyTokens > 0 {
                        LabeledContent(tr("tokensSafety"), value: "\(safetyTokens)")
                    }
                }
            }
            .navigationTitle(tr("messageInfo"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("done")) { dismiss() }
                }
            }
        }
    }
}
