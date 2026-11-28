import SwiftUI

// MARK: - Branch switcher

/// "< 2 / 3 >" version switcher shown under messages with sibling edits/regenerations.
struct BranchSwitcher: View {
    var versions: MessageVersions?
    var disabled: Bool
    var onSelect: (String) -> Void

    var body: some View {
        if let versions, versions.count > 1 {
            let prevDisabled = disabled || versions.previous == nil
            let nextDisabled = disabled || versions.next == nil
            HStack(spacing: 0) {
                Button {
                    if let id = versions.previous {
                        onSelect(id)
                    }
                } label: {
                    DSIconView(icon: .chevronRight, relativeTo: .caption, size: 12, weight: .semibold)
                        .scaleEffect(x: -1, y: 1)
                        .foregroundStyle(prevDisabled ? Color.tertiaryText : Color.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileScaleButtonStyle(scale: 0.90))
                .hoverEffect(.highlight)
                .padding(.horizontal, -6)
                .disabled(prevDisabled)
                .accessibilityLabel(tr("previousVersion"))

                Text("\(versions.index + 1) / \(versions.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.secondaryText)

                Button {
                    if let id = versions.next {
                        onSelect(id)
                    }
                } label: {
                    DSIconView(icon: .chevronRight, relativeTo: .caption, size: 12, weight: .semibold)
                        .foregroundStyle(nextDisabled ? Color.tertiaryText : Color.secondaryText)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileScaleButtonStyle(scale: 0.90))
                .hoverEffect(.highlight)
                .padding(.horizontal, -6)
                .disabled(nextDisabled)
                .accessibilityLabel(tr("nextVersion"))
            }
            .foregroundStyle(Color.secondaryText)
            .sensoryFeedback(.selection, trigger: versions.index)
        }
    }
}

/// Compact vector icon button used in assistant message action bars.
struct MessageActionButton: View {
    var icon: DSIcon
    var label: String
    var active = false
    var disabled = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            DSIconView(icon: icon, relativeTo: .body, size: 15, weight: .regular)
                .foregroundStyle(active ? Color.brandText : (disabled ? Color.tertiaryText : Color.secondaryText))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactileScaleButtonStyle(scale: 0.90))
        .hoverEffect(.highlight)
        .disabled(disabled)
        .accessibilityLabel(label)
    }
}

/// Copy button with transient SF Symbol checkmark morph & sensory feedback.
struct CopyActionButton: View {
    var text: String
    @State private var copied = false
    @State private var copyCount = 0
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        Button {
            resetTask?.cancel()
            UIPasteboard.general.string = text
            copied = true
            copyCount += 1
            resetTask = Task {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled else { return }
                copied = false
            }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.body)
                .imageScale(.small)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(copied ? Color.brandText : Color.secondaryText)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactileScaleButtonStyle(scale: 0.90))
        .hoverEffect(.highlight)
        .sensoryFeedback(.success, trigger: copyCount)
        .accessibilityLabel(tr(copied ? "copied" : "copy"))
    }
}

// MARK: - User message

struct UserMessageView: View, Equatable {
    var sessionId: String
    var message: UserMessage
    var versions: MessageVersions?
    var busy: Bool

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var bubbleNS
    @ScaledMetric(relativeTo: .body) private var bodyFontSize: CGFloat = MarkdownStyle.body.baseFontSize
    @State private var editing = false
    @State private var draft = ""
    @State private var copyTrigger = 0
    @FocusState private var editorFocused: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.versions == rhs.versions && lhs.busy == rhs.busy && lhs.sessionId == rhs.sessionId
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: DSSpacing.xs) {
            if !message.files.isEmpty {
                MessageAttachmentsView(files: message.files)
                    .contextMenu {
                        userBubbleMenuItems
                    }
            }
            if editing {
                editor
            } else if !message.content.isEmpty {
                HStack {
                    Spacer(minLength: 56)
                    SelectableAttributedText(
                        attributedText: MarkdownAttributedBuilder.plainUserMessage(message.content, fontSize: bodyFontSize),
                        renderSignature: userTextSignature,
                        fillAvailableWidth: false,
                        accessibilitySummary: message.content
                    )
                    .environment(\.messageEditMenuActions, userEditActions())
                    .padding(.horizontal, DSSpacing.lg - 1)
                    .padding(.vertical, DSSpacing.sm + 2)
                    .background(Color.userBubble, in: RoundedRectangle(cornerRadius: DSRadius.bubble, style: .continuous))
                    .modifier(MatchedBubbleModifier(id: "userBubble", namespace: bubbleNS, active: !reduceMotion))
                }
            }
            if !editing, let versions, versions.count > 1 {
                BranchSwitcher(versions: versions, disabled: busy) { id in
                    container.chatStore.selectVersion(sessionId, messageId: id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .sensoryFeedback(.success, trigger: copyTrigger)
    }

    private func userEditActions() -> MessageEditMenuActions {
        var actions = MessageEditMenuActions()
        actions.copyAllTitle = tr("copyFullMessage")
        actions.onCopyAll = {
            UIPasteboard.general.string = message.content
            copyTrigger += 1
            windowSession.toast.show(tr("copied"), style: .success)
        }
        if !busy {
            actions.editTitle = tr("editMessage")
            actions.onEdit = { startEditing() }
        }
        return actions
    }

    private var userTextSignature: Int {
        var hasher = Hasher()
        hasher.combine(message.content)
        hasher.combine(Int((bodyFontSize * 10).rounded()))
        hasher.combine(colorScheme == .dark)
        hasher.combine(busy)
        return hasher.finalize()
    }

    @ViewBuilder
    private var userBubbleMenuItems: some View {
        if !editing {
            if !message.content.isEmpty {
                Button {
                    UIPasteboard.general.string = message.content
                    copyTrigger += 1
                } label: {
                    Label(tr("copy"), systemImage: "doc.on.doc")
                }
            }
            Button { startEditing() } label: {
                Label(tr("editMessage"), systemImage: "pencil")
            }
            .disabled(busy)
        }
    }

    private func startEditing() {
        draft = message.content
        withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
            editing = true
        }
        editorFocused = true
    }

    private var editor: some View {
        let canSend = !busy && !(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && message.files.isEmpty)
        return VStack(alignment: .trailing, spacing: DSSpacing.sm + 2) {
            TextField(tr("chatInputPlaceholderChat"), text: $draft, axis: .vertical)
                .lineLimit(1...10)
                .font(DSFont.body)
                .foregroundStyle(Color.primaryText)
                .tint(Color.brand)
                .focused($editorFocused)
            HStack(spacing: DSSpacing.sm) {
                Button {
                    withAnimation(reduceMotion ? nil : DSMotion.quickSpring) { editing = false }
                } label: {
                    Text(tr("cancel"))
                        .font(DSFont.meta.weight(.medium))
                        .foregroundStyle(Color.secondaryText)
                        .padding(.horizontal, DSSpacing.sm)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.vertical, -8)

                Button {
                    guard windowSession.router.ensureAPIKey() else { return }
                    if container.chatStore.edit(sessionId, messageId: message.id, content: draft) {
                        withAnimation(reduceMotion ? nil : DSMotion.quickSpring) { editing = false }
                    }
                } label: {
                    Text(tr("editSend"))
                        .font(DSFont.meta.weight(.semibold))
                        .foregroundStyle(canSend ? Color.white : Color.tertiaryText)
                        .padding(.horizontal, DSSpacing.md + 2)
                        .padding(.vertical, DSSpacing.xs + 1)
                        .background(canSend ? Color.brand : Color.subtleFill, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Capsule())
                }
                .buttonStyle(TactileScaleButtonStyle(scale: 0.96))
                .padding(.vertical, -8)
                .disabled(!canSend)
            }
        }
        .padding(DSSpacing.md + 2)
        .background(Color.userBubble, in: RoundedRectangle(cornerRadius: DSRadius.bubble, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.bubble, style: .continuous)
                .stroke(editorFocused ? Color.brand.opacity(0.35) : Color.hairline, lineWidth: 1)
        )
        .modifier(MatchedBubbleModifier(id: "userBubble", namespace: bubbleNS, active: !reduceMotion))
    }
}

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
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                DSIconView(icon: .warning, size: 15)
                    .foregroundStyle(Color.errorText)
                VStack(alignment: .leading, spacing: 6) {
                    Text(notice.text)
                        .foregroundStyle(Color.errorText)
                        .font(.subheadline)
                    HStack(spacing: 14) {
                        switch notice.action {
                        case .apiKey:
                            Button(tr("changeApiKey")) { windowSession.router.openSettings(.accountAndAPI) }
                        case .topUp:
                            Link(tr("topUp"), destination: Self.topUpURL)
                        case nil:
                            EmptyView()
                        }
                        if message.error?.kind == .upload {
                            if message.error?.retryable == true {
                                Button(tr("retry")) {
                                    guard windowSession.router.ensureAPIKey() else { return }
                                    container.chatStore.retryUpload(sessionId, messageId: message.id)
                                }
                                .disabled(busy)
                            }
                        } else if notice.action == nil {
                            Button(tr("retry")) {
                                guard windowSession.router.ensureAPIKey() else { return }
                                container.chatStore.regenerate(sessionId, messageId: message.id)
                            }
                            .disabled(busy)
                        }
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.brandText)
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

        let trailingPills = Group {
            if hasTrailingPills {
                HStack(spacing: DSSpacing.sm) {
                    if !searchResults.isEmpty {
                        Button {
                            windowSession.router.sources = SourcesPayload(title: tr("searchResult"), sources: searchResults)
                        } label: {
                            HStack(spacing: 6) {
                                SiteThumbnails(sources: searchResults, size: 15)
                                Text(tr(searchResults.count == 1 ? "messageSearchSummary" : "messageSearchSummaries",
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

        Group {
            if showFullControls || hasTrailingPills || hasSwitcher {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DSSpacing.sm) {
                        leadingButtons
                        Spacer(minLength: DSSpacing.xxs)
                        trailingPills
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
private struct ReadAloudActionButton: View {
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

private struct MessageInfoSheet: View {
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

/// Three fading dots shown while waiting for the first stream event (`AssistantMessage.module.css`).
struct TypingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if reduceMotion {
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(Color.secondaryText)
                        .frame(width: 6, height: 6)
                        .opacity(0.45 + 0.25 * Double(index))
                }
            }
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: scenePhase != .active)) { context in
                let t = context.date.timeIntervalSinceReferenceDate
                HStack(spacing: 5) {
                    ForEach(0..<3, id: \.self) { index in
                        let phase = (sin(t * 4.2 - Double(index) * 0.75) + 1) / 2
                        Circle()
                            .fill(Color.secondaryText)
                            .frame(width: 6, height: 6)
                            .opacity(0.25 + 0.75 * phase)
                    }
                }
            }
        }
    }
}

private struct MatchedBubbleModifier: ViewModifier {
    var id: String
    var namespace: Namespace.ID
    var active: Bool

    func body(content: Content) -> some View {
        if active {
            content.matchedGeometryEffect(id: id, in: namespace)
        } else {
            content
        }
    }
}

#if DEBUG
#Preview("UserMessage · Light / Dark / AX3") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    let versions = MessageVersions(ids: ["v1", "v2"], index: 1)
    VStack(spacing: DSSpacing.lg) {
        UserMessageView(sessionId: "preview-session-rich", message: PreviewFixtures.sampleUserMessage, versions: versions, busy: false)
            .environment(\.appContainer, container)
            .environment(\.colorScheme, .light)

        UserMessageView(sessionId: "preview-session-rich", message: PreviewFixtures.sampleUserMessage, versions: versions, busy: false)
            .environment(\.appContainer, container)
            .environment(\.dynamicTypeSize, .accessibility3)
    }
    .padding(DSSpacing.lg)
    .background(Color.chatBackground)
}

#Preview("AssistantMessage · Finished Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    ScrollView {
        AssistantMessageView(
            sessionId: "preview-session-rich",
            message: PreviewFixtures.sampleAssistantFinished,
            isLast: true,
            streaming: false,
            busy: false,
            versions: MessageVersions(ids: ["alt", "main"], index: 1)
        )
        .padding(DSSpacing.lg)
    }
    .background(Color.chatBackground)
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .preferredColorScheme(.light)
}

#Preview("AssistantMessage · Streaming Dark EN") {
    let container = AppContainer.preview(locale: .enUS, theme: .dark)
    ScrollView {
        AssistantMessageView(
            sessionId: "preview-session-rich",
            message: PreviewFixtures.sampleAssistantStreaming,
            isLast: true,
            streaming: true,
            busy: true,
            versions: nil
        )
        .padding(DSSpacing.lg)
    }
    .background(Color.chatBackground)
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.enUS.foundationLocale)
    .preferredColorScheme(.dark)
}

#Preview("AssistantMessage · Error & Refusal AX3") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    ScrollView {
        VStack(alignment: .leading, spacing: DSSpacing.xxl) {
            AssistantMessageView(
                sessionId: "preview-session-rich",
                message: PreviewFixtures.sampleAssistantError,
                isLast: false,
                streaming: false,
                busy: false
            )
            AssistantMessageView(
                sessionId: "preview-session-rich",
                message: PreviewFixtures.sampleAssistantRefusal,
                isLast: true,
                streaming: false,
                busy: false
            )
        }
        .padding(DSSpacing.lg)
    }
    .background(Color.chatBackground)
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .environment(\.dynamicTypeSize, .accessibility3)
    .preferredColorScheme(.light)
}
#endif
