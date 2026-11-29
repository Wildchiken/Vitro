import SwiftUI

// MARK: - Editorial Message Stream

/// Scrollable message list following the selected branch path.
/// Anchors newly sent questions near the top so answers stream downward into open canvas;
/// stops following as soon as the user scrolls up and surfaces a floating "scroll to bottom" pill.
struct MessageListView: View {
    var session: Session

    private struct ScrollObservation: Equatable {
        var isAtBottom: Bool
        var minY: CGFloat
    }

    /// Conversations up to this many messages lay out eagerly (see `MessageStack`).
    private static let eagerLayoutLimit = 40

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAtBottom = true
    @State private var autoFollow = false
    @State private var userDragging = false
    @State private var viewportHeight: CGFloat = 0
    @State private var anchoredUserMessageId: String?
    @State private var anchoredUserHeight: CGFloat = 0
    @State private var anchoredReplyHeight: CGFloat = 0
    @State private var lastVisibleMinY: CGFloat = 0
    @State private var didRestoreScroll = false
    @State private var lastSeenLastId: String?
    @State private var highlightedMessageId: String?
    @State private var highlightClearTask: Task<Void, Never>?

    var body: some View {
        let store = container.chatStore
        let derived = store.derivedView(for: session.id)
            ?? DerivedSessionView(path: Branches.visibleMessages(session), versions: Branches.versions(session))
        let path = derived.path
        let versions = derived.versions
        let streaming = store.isStreaming(session.id)
        let activeStream = store.activeStream(for: session.id)
        let lastId = path.last?.id
        let lastUserId = path.last(where: { $0.user != nil })?.id
        let tailSpacerHeight = anchoredUserMessageId != nil
            ? max(0, viewportHeight - anchoredUserHeight - anchoredReplyHeight - 56)
            : 0
        let messageTransition: AnyTransition = reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 12)),
                removal: .opacity
            )

        ScrollViewReader { proxy in
            ScrollView {
                MessageStack(eager: path.count <= Self.eagerLayoutLimit) {
                    ForEach(Array(path.enumerated()), id: \.element.id) { index, message in
                        Group {
                            switch message {
                            case let .user(user):
                                UserMessageView(
                                    sessionId: session.id,
                                    message: user,
                                    versions: versions[user.id],
                                    busy: streaming
                                )
                                .equatable()
                            case let .assistant(reply):
                                if reply.id == lastId, let activeStream, activeStream.messageId == reply.id {
                                    StreamingAssistantRow(
                                        sessionId: session.id,
                                        stream: activeStream,
                                        isLast: true,
                                        busy: streaming,
                                        versions: versions[reply.id]
                                    )
                                } else {
                                    AssistantMessageView(
                                        sessionId: session.id,
                                        message: reply,
                                        isLast: reply.id == lastId,
                                        streaming: streaming && reply.id == lastId,
                                        busy: streaming,
                                        versions: versions[reply.id]
                                    )
                                    .equatable()
                                }
                            }
                        }
                        .id(message.id)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            if message.id == lastUserId {
                                anchoredUserHeight = height
                            } else if message.id == lastId {
                                anchoredReplyHeight = height
                            }
                        }
                        .onScrollVisibilityChange(threshold: 0.15) { visible in
                            if visible && !streaming && !isAtBottom && windowSession.router.pendingScrollTarget?.sessionId != session.id {
                                windowSession.scrollAnchors[session.id] = message.id
                            }
                        }
                        .padding(highlightedMessageId == message.id ? DSSpacing.xs : 0)
                        .background {
                            if highlightedMessageId == message.id {
                                RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                                    .fill(Color.brand.opacity(0.08))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                                            .strokeBorder(Color.brand.opacity(0.28), lineWidth: 1)
                                    )
                            }
                        }
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: highlightedMessageId)
                        .padding(.top, turnTopPadding(at: index, in: path))
                        .transition(messageTransition)
                    }

                    Color.clear
                        .frame(height: 1)
                        .id("bottom-sentinel")

                    if tailSpacerHeight > 0 {
                        Color.clear
                            .frame(height: tailSpacerHeight)
                            .accessibilityHidden(true)
                    }
                }
                .animation(reduceMotion ? nil : DSMotion.spring, value: MessagePathKey(count: path.count, lastId: lastId))
                .padding(.horizontal, DSSpacing.lg)
                .padding(.vertical, DSSpacing.md)
                .frame(maxWidth: DSLayout.readableWidth)
                .frame(maxWidth: .infinity)
            }
            .softScrollEdges(.all)
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                if newHeight > 0 && abs(viewportHeight - newHeight) > 0.5 {
                    viewportHeight = newHeight
                }
            }
            .onScrollPhaseChange { _, newPhase in
                userDragging = (newPhase == .interacting || newPhase == .decelerating)
                if userDragging && autoFollow {
                    autoFollow = false
                }
            }
            .onScrollGeometryChange(for: ScrollObservation.self) { geometry in
                guard geometry.visibleRect.height > 0 else {
                    return ScrollObservation(isAtBottom: true, minY: geometry.visibleRect.minY)
                }
                let realContentBottom = max(0, geometry.contentSize.height - tailSpacerHeight)
                let atBottom: Bool = if realContentBottom <= geometry.visibleRect.height + 4 {
                    true
                } else {
                    geometry.visibleRect.maxY >= realContentBottom - 48
                }
                return ScrollObservation(isAtBottom: atBottom, minY: geometry.visibleRect.minY)
            } action: { _, obs in
                if userDragging && obs.minY < lastVisibleMinY - 4 && autoFollow {
                    autoFollow = false
                }
                lastVisibleMinY = obs.minY
                isAtBottom = obs.isAtBottom
                if obs.isAtBottom {
                    windowSession.scrollAnchors.removeValue(forKey: session.id)
                }
                if userDragging && !obs.isAtBottom {
                    autoFollow = false
                }
            }
            .onAppear {
                lastSeenLastId = lastId
                if streaming, let uid = lastUserId,
                   windowSession.router.pendingScrollTarget?.sessionId != session.id {
                    anchoredUserMessageId = uid
                    autoFollow = false
                    Task { @MainActor in
                        await Task.yield()
                        withAnimation(reduceMotion ? nil : DSMotion.spring) {
                            proxy.scrollTo(uid, anchor: .top)
                        }
                    }
                } else if !didRestoreScroll,
                          !streaming,
                          windowSession.router.pendingScrollTarget?.sessionId != session.id,
                          let savedAnchor = windowSession.scrollAnchors[session.id],
                          savedAnchor != lastId,
                          path.contains(where: { $0.id == savedAnchor }) {
                    didRestoreScroll = true
                    Task { @MainActor in
                        await Task.yield()
                        proxy.scrollTo(savedAnchor, anchor: .center)
                    }
                } else if !streaming, windowSession.router.pendingScrollTarget?.sessionId != session.id {
                    // On iPhone the chat is pushed onto a stack, so its height changes during the push and
                    // `defaultScrollAnchor(.bottom)` can settle short of the end on very tall content (largest
                    // text sizes). Re-anchor once the push has laid out, unless the user already scrolled.
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(80))
                        guard !userDragging else { return }
                        proxy.scrollTo("bottom-sentinel", anchor: .bottom)
                    }
                }
            }
            .onChange(of: lastId) { oldLastId, newLastId in
                guard newLastId != lastSeenLastId else { return }
                lastSeenLastId = newLastId
                guard windowSession.router.pendingScrollTarget?.sessionId != session.id,
                      highlightedMessageId == nil else { return }
                if streaming, let uid = lastUserId {
                    anchoredUserMessageId = uid
                    anchoredReplyHeight = 0
                    autoFollow = false
                    Task { @MainActor in
                        await Task.yield()
                        withAnimation(reduceMotion ? nil : DSMotion.spring) {
                            proxy.scrollTo(uid, anchor: .top)
                        }
                    }
                } else if oldLastId != nil && autoFollow {
                    withAnimation(reduceMotion ? nil : DSMotion.spring) {
                        proxy.scrollTo("bottom-sentinel", anchor: .bottom)
                    }
                }
            }
            .task(id: ScrollTargetKey(
                targetId: windowSession.router.pendingScrollTarget?.id,
                sessionId: session.id,
                messageCount: path.count
            )) {
                guard let target = windowSession.router.pendingScrollTarget,
                      target.sessionId == session.id,
                      path.contains(where: { $0.id == target.messageId }) else { return }
                windowSession.router.pendingScrollTarget = nil
                autoFollow = false
                anchoredUserMessageId = nil
                highlightedMessageId = target.messageId
                try? await Task.sleep(for: .milliseconds(60))
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : DSMotion.spring) {
                    proxy.scrollTo(target.messageId, anchor: .center)
                }
                highlightClearTask?.cancel()
                highlightClearTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(1.8))
                    guard !Task.isCancelled else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) {
                        if highlightedMessageId == target.messageId {
                            highlightedMessageId = nil
                        }
                    }
                }
            }
            .onDisappear {
                highlightClearTask?.cancel()
                highlightClearTask = nil
            }
            .background {
                if let activeStream {
                    StreamAutoScrollProbe(stream: activeStream) {
                        if autoFollow {
                            proxy.scrollTo("bottom-sentinel", anchor: .bottom)
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                if !isAtBottom {
                    Button {
                        anchoredUserMessageId = nil
                        autoFollow = streaming
                        withAnimation(reduceMotion ? nil : DSMotion.spring) {
                            proxy.scrollTo("bottom-sentinel", anchor: .bottom)
                        }
                    } label: {
                        DSIconView(icon: .chevronDown, size: 14, weight: .semibold)
                            .foregroundStyle(Color.primaryText)
                            .frame(width: 38, height: 38)
                            .floatingGlass(in: Circle(), interactive: true)
                            .frame(width: 44, height: 44)
                            .contentShape(Circle())
                    }
                    .buttonStyle(TactileScaleButtonStyle())
                    .hoverEffect(.highlight)
                    .padding(.bottom, 10)
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                    .accessibilityLabel(tr("scrollToBottom"))
                    .accessibilityIdentifier("chat.scrollToBottomButton")
                }
            }
            .animation(reduceMotion ? nil : DSMotion.quickSpring, value: isAtBottom)
        }
    }

    private func turnTopPadding(at index: Int, in path: [Message]) -> CGFloat {
        guard index > 0 else { return 0 }
        // Design spec: 12 pt between a question and its reply, 24 pt between turns.
        if case .user = path[index - 1], case .assistant = path[index] {
            return DSSpacing.md
        }
        return DSSpacing.xl
    }
}

struct ScrollTargetKey: Equatable {
    var targetId: UUID?
    var sessionId: String
    var messageCount: Int
}

struct MessagePathKey: Equatable {
    var count: Int
    var lastId: String?
}

/// Isolated streaming leaf row so 60ms deltas never invalidate historical message rows.
struct StreamingAssistantRow: View {
    var sessionId: String
    var stream: ActiveStreamState
    var isLast: Bool
    var busy: Bool
    var versions: MessageVersions?

    var body: some View {
        AssistantMessageView(
            sessionId: sessionId,
            message: stream.reply,
            isLast: isLast,
            streaming: true,
            busy: busy,
            versions: versions
        )
    }
}

/// Observes only `stream.revision` to keep scroll anchored without touching `MessageListView.body`.
struct StreamAutoScrollProbe: View {
    var stream: ActiveStreamState
    var onTick: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        .onChange(of: stream.revision) { _, _ in
                onTick()
            }
    }
}

/// Message column. `LazyVStack` estimates the height of rows it has not built; a few very tall rows
/// (long replies at the largest accessibility text sizes) throw the estimate off far enough that the
/// bottom-anchored viewport opens on an area with no rows built, i.e. a blank screen until the user scrolls.
/// Short conversations gain nothing from laziness, so they use a plain `VStack`.
private struct MessageStack<Content: View>: View {
    var eager: Bool
    @ViewBuilder var content: Content

    var body: some View {
        if eager {
            VStack(alignment: .leading, spacing: 0) { content }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) { content }
        }
    }
}
