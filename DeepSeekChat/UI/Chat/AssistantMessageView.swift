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
                MarkdownView(answer.markdown, style: .body, isStreaming: streaming, sources: layout.sources) { source in
                    windowSession.router.sources = SourcesPayload(title: tr("sources"), sources: [source], focused: source)
                }
                .environment(\.messageEditMenuActions, editActions)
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
            if !streaming {
                actionBar(
                    copyText: copyText,
                    responseText: contextResponseText,
                    refused: refused,
                    searchResults: refused ? [] : layout.searchResults
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
        if !copyText.isEmpty {
            actions.copyAllTitle = tr("copyFullReply")
            actions.onCopyAll = {
                UIPasteboard.general.string = copyText
                windowSession.toast.show(tr("copied"), style: .success)
            }
        }
        if !responseText.isEmpty {
            let reading = container.readAloud.messageId == message.id
            actions.readAloudTitle = tr(reading ? "ttsStop" : "ttsPlay")
            actions.readAloudIcon = reading ? "stop.circle" : "speaker.wave.2"
            actions.onReadAloud = {
                container.readAloud.toggle(messageId: message.id, text: responseText)
            }
        }
        if !refused && !busy {
            actions.regenerateTitle = tr("regenerate")
            actions.onRegenerate = {
                guard windowSession.router.ensureAPIKey() else { return }
                container.chatStore.regenerate(sessionId, messageId: message.id)
            }
        }
        return actions
    }

    private var interruptedBanner: some View {
        let canContinue = isLast && ReplyLogic.canContinue(message)
        let cardShape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
        return HStack(spacing: DSSpacing.sm) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(DSFont.rowTitle)
                .foregroundStyle(Color.orange)
                .accessibilityHidden(true)

            Text(tr("replyBackgroundInterrupted"))
                .font(DSFont.meta)
                .foregroundStyle(Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: DSSpacing.xxs)

            Button {
                guard windowSession.router.ensureAPIKey() else { return }
                container.readAloud.stop()
                if canContinue {
                    container.chatStore.continueReply(sessionId, messageId: message.id)
                } else {
                    container.chatStore.regenerate(sessionId, messageId: message.id)
                }
            } label: {
                Text(tr(canContinue ? "continueGenerating" : "regenerate"))
                    .font(DSFont.meta.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, DSSpacing.md)
                    .padding(.vertical, 6)
                    .background(Color.brand, in: Capsule())
                    .frame(minHeight: 34)
                    .contentShape(Capsule())
            }
            .buttonStyle(TactileScaleButtonStyle(scale: 0.96))
            .disabled(busy)
            .accessibilityIdentifier("assistant.continueInterruptedButton")
        }
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, DSSpacing.sm)
        .background(Color.subtleFill, in: cardShape)
        .overlay(cardShape.stroke(Color.hairline, lineWidth: 0.75))
    }

    @ViewBuilder
    private func noticeView(_ notice: ReplyNotice) -> some View {
        if notice.presentation == .response {
            MarkdownView(notice.text, style: .body)
        } else {
            let isUpload = message.error?.kind == .upload
            let canRetry = isUpload ? message.error?.retryable == true : notice.action == nil
            VStack(alignment: .leading, spacing: DSSpacing.md) {
                HStack(alignment: .firstTextBaseline, spacing: DSSpacing.sm) {
                    DSIconView(icon: .warning, size: 15)
                        .foregroundStyle(Color.errorText)
                    Text(notice.text)
                        .font(.subheadline)
                        .foregroundStyle(Color.primaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if notice.action != nil || canRetry {
                    HStack(spacing: DSSpacing.sm) {
                        switch notice.action {
                        case .apiKey:
                            Button(tr("changeApiKey")) { windowSession.router.openSettings(.accountAndAPI) }
                        case .topUp:
                            Link(tr("topUp"), destination: Self.topUpURL)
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
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .tint(Color.brand)
                }
            }
            .padding(DSSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.errorFill, in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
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
    private func actionBar(copyText: String, responseText: String, refused: Bool, searchResults: [Source]) -> some View {
        let hasDetails = message.model != nil || message.usage != nil
        let showFullControls = isLast || isHovering
        let showInlineContinue = isLast && ReplyLogic.canContinue(message) && message.interruptedByBackground != true
        let hasTrailingPills = !searchResults.isEmpty || showInlineContinue
        let isAccessibilitySize = dynamicTypeSize >= .accessibility1

        // Only the latest reply keeps its actions on screen; earlier replies get the same
        // copy / read aloud / regenerate items from the long-press text menu (design spec).
        let leadingButtons = HStack(spacing: isAccessibilitySize ? -2 : -10) {
            if showFullControls {
                if !copyText.isEmpty {
                    CopyActionButton(text: copyText)
                }
                if !responseText.isEmpty {
                    ReadAloudActionButton(messageId: message.id, text: responseText)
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
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.leading, isAccessibilitySize ? -6 : -14)
        .padding(.vertical, -5)

        let switcher = BranchSwitcher(versions: versions, disabled: busy) { id in
            container.chatStore.selectVersion(sessionId, messageId: id)
        }
        .fixedSize()
        .padding(.vertical, -5)
        let hasSwitcher = (versions?.count ?? 0) > 1

        let trailingPills = footerPills(searchResults: searchResults, showInlineContinue: showInlineContinue, compact: false)
        let compactPills = footerPills(searchResults: searchResults, showInlineContinue: showInlineContinue, compact: true)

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
                if reading && readAloud.status == .playing {
                    ReadingBarsView(mode: .playing)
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
        .accessibilityLabel(tr(reading ? "ttsStop" : "ttsPlay"))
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
