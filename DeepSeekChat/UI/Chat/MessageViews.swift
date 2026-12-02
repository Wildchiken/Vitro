import SwiftUI

// MARK: - Branch switcher

/// Version switcher for messages with sibling edits/regenerations: "‹ 2 / 3 ›" with small borderless system
/// buttons, matching the weight of the message action icons.
struct BranchSwitcher: View {
    var versions: MessageVersions?
    var disabled: Bool
    var onSelect: (String) -> Void

    var body: some View {
        if let versions, versions.count > 1 {
            HStack(spacing: 0) {
                Button {
                    if let id = versions.previous { onSelect(id) }
                } label: {
                    Image(systemName: "chevron.left")
                        .frame(minWidth: 36, minHeight: 44)
                }
                .disabled(disabled || versions.previous == nil)
                .accessibilityLabel(tr("previousVersion"))

                Text("\(versions.index + 1) / \(versions.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Color.secondaryText)
                    .accessibilityLabel(tr("versionPosition", ["index": String(versions.index + 1), "count": String(versions.count)]))

                Button {
                    if let id = versions.next { onSelect(id) }
                } label: {
                    Image(systemName: "chevron.right")
                        .frame(minWidth: 36, minHeight: 44)
                }
                .disabled(disabled || versions.next == nil)
                .accessibilityLabel(tr("nextVersion"))
            }
            .buttonStyle(.borderless)
            .font(.caption.weight(.semibold))
            .tint(Color.secondaryText)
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
    @Environment(\.findHighlight) private var findHighlight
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
                        attributedText: FindHighlight.marked(
                            findHighlight,
                            MarkdownAttributedBuilder.plainUserMessage(message.content, fontSize: bodyFontSize)
                        ),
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
        let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        actions.message.append(MessageMenuItem(title: tr("copyFullMessage"), systemImage: "doc.on.doc") {
            UIPasteboard.general.string = message.content
            copyTrigger += 1
            windowSession.toast.show(tr("copied"), style: .success)
        })
        if !busy {
            actions.message.append(MessageMenuItem(title: tr("editMessage"), systemImage: "pencil") {
                startEditing()
            })
        }
        actions.message.append(MessageMenuItems.longImageItem(
            sessionId: sessionId, messageId: message.id, windowSession: windowSession
        ))
        if !text.isEmpty {
            actions.message.append(MessageMenuItems.shareItem(text: text))
            actions.message.append(MessageMenuItems.quoteItem(
                text: text, sessionId: sessionId, container: container, windowSession: windowSession
            ))
        }
        return actions
    }

    private var userTextSignature: Int {
        var hasher = Hasher()
        hasher.combine(message.content)
        hasher.combine(Int((bodyFontSize * 10).rounded()))
        hasher.combine(colorScheme == .dark)
        hasher.combine(busy)
        hasher.combine(findHighlight)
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

struct MatchedBubbleModifier: ViewModifier {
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
