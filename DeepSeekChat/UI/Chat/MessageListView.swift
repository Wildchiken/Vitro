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
    /// How far below the navigation bar text fades out.
    private static let topFadeHeight: CGFloat = 24

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAtBottom = true
    @State private var autoFollow = false
    /// The user scrolled during this reply: don't start following it until they come back to the end.
    @State private var followHeld = false
    @State private var userDragging = false
    @State private var viewportHeight: CGFloat = 0
    @State private var anchoredUserMessageId: String?
    @State private var anchoredUserHeight: CGFloat = 0
    @State private var anchoredReplyHeight: CGFloat = 0
    @State private var lastVisibleMinY: CGFloat = 0
    @State private var didRestoreScroll = false
    @State private var lastSeenLastId: String?
    @State private var highlightedMessageId: String?
    @State private var findMark: FindMark?
    @State private var jumpTask: Task<Void, Never>?
    @State private var builtRows = BuiltRows()
    @State private var heights = BlockHeights()
    @State private var shownPath = ShownPath()

    /// The path as last drawn, so the next draw can tell a version switch and which way it went.
    /// A plain class: remembering it must not redraw the list.
    private final class ShownPath {
        var ids: [String] = []
    }

    /// Rows the stack has built. A plain class: tracking them must not redraw the list.
    private final class BuiltRows {
        var ids: Set<String> = []
    }

    private struct FindMark: Equatable {
        var messageId: String
        var term: String
    }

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
        let pathIds = path.map(\.id)
        let switchDirection = Branches.switchDirection(from: shownPath.ids, to: pathIds, versions: versions)
        let messageTransition: AnyTransition = reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 12)),
                removal: .opacity
            )
        // Switching versions: the list's own animation is off for the change, so the old branch goes at once
        // (left to fade, it was drawn where it stood, over the new one), and the new branch's rows slide in
        // themselves from the side of the arrow that was tapped.
        let switchSlide: CGFloat? = reduceMotion ? nil : switchDirection.map { CGFloat($0) * 40 }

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
                                AssistantRow(
                                    sessionId: session.id,
                                    reply: reply,
                                    live: reply.id == lastId && activeStream?.messageId == reply.id ? activeStream : nil,
                                    isLast: reply.id == lastId,
                                    streaming: streaming && reply.id == lastId,
                                    busy: streaming,
                                    versions: versions[reply.id]
                                )
                                .equatable()
                            }
                        }
                        .environment(\.findHighlight, findMark?.messageId == message.id ? findMark?.term : nil)
                        .modifier(MessageSelectModifier(sessionId: session.id, messageId: message.id))
                        .id(message.id)
                        .onAppear { builtRows.ids.insert(message.id) }
                        .onDisappear { builtRows.ids.remove(message.id) }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                            heights.values[message.id] = height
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
                        .modifier(SlideInOnAppear(from: switchSlide))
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
                .animation(
                    reduceMotion || switchDirection != nil ? nil : DSMotion.spring,
                    value: MessagePathKey(count: path.count, lastId: lastId)
                )
                .environment(\.blockHeights, heights)
                .padding(.horizontal, DSSpacing.lg)
                // Room between the last reply's buttons and the composer card: they nearly touched.
                .padding(.bottom, DSSpacing.xl)
                .frame(maxWidth: DSLayout.readableWidth)
                .frame(maxWidth: .infinity)
            }
            // A margin as tall as the fade below, not padding: `scrollTo(anchor: .top)` honours it, so a newly
            // sent question lands under the fade rather than inside it.
            .contentMargins(.top, Self.topFadeHeight, for: .scrollContent)
            // Bottom only: at the top the content is clipped under the bar (see `ChatScreen`).
            .softScrollEdges(.bottom)
            .hideTopScrollEdgeEffect()
            // A clipped edge alone slices the line passing under it in half; dissolve the text into it instead.
            .overlay(alignment: .top) {
                LinearGradient(
                    stops: [
                        .init(color: Color.chatBackground, location: 0),
                        .init(color: Color.chatBackground.opacity(0.75), location: 0.4),
                        .init(color: Color.chatBackground.opacity(0), location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: Self.topFadeHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                if newHeight > 0 && abs(viewportHeight - newHeight) > 0.5 {
                    viewportHeight = newHeight
                }
            }
            .onScrollPhaseChange { _, newPhase in
                userDragging = (newPhase == .interacting || newPhase == .decelerating)
                if userDragging {
                    autoFollow = false
                    if streaming { followHeld = true }
                } else if newPhase == .idle, followHeld, isAtBottom {
                    // Scrolled back down to the end: follow again.
                    followHeld = false
                    autoFollow = streaming
                }
            }
            .onScrollGeometryChange(for: ScrollObservation.self) { geometry in
                guard geometry.visibleRect.height > 0 else {
                    return ScrollObservation(isAtBottom: true, minY: geometry.visibleRect.minY)
                }
                let realContentBottom = max(0, geometry.contentSize.height - tailSpacerHeight)
                // The scroll view runs on under the composer, where nothing shows: that part isn't "visible".
                let covered = geometry.contentInsets.bottom
                let atBottom: Bool = if realContentBottom <= geometry.visibleRect.height - geometry.contentInsets.top - covered + 4 {
                    true
                } else {
                    geometry.visibleRect.maxY - covered >= realContentBottom - 48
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
            .onChange(of: pathIds, initial: true) { _, ids in shownPath.ids = ids }
            .onChange(of: streaming) { _, isStreaming in
                // The action bar staggers in under a finished reply: bring it into view if we were following.
                guard !isStreaming, autoFollow else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    guard autoFollow, !userDragging else { return }
                    withAnimation(reduceMotion ? nil : DSMotion.spring) {
                        proxy.scrollTo("bottom-sentinel", anchor: .bottom)
                    }
                }
            }
            .onChange(of: lastId) { oldLastId, newLastId in
                guard newLastId != lastSeenLastId else { return }
                lastSeenLastId = newLastId
                guard windowSession.router.pendingScrollTarget?.sessionId != session.id else { return }
                // A new message wins over a search jump that is still marked.
                endJump()
                if streaming, let uid = lastUserId {
                    anchoredUserMessageId = uid
                    anchoredReplyHeight = 0
                    autoFollow = false
                    followHeld = false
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
                jump(to: target, in: path.map(\.id), proxy: proxy)
            }
            .onDisappear { endJump() }
            .background {
                if let activeStream {
                    StreamAutoScrollProbe(stream: activeStream) {
                        // The question sits at the top while the reply grows under it; once the reply has
                        // filled the room below, keep its newest lines in view.
                        if !autoFollow, !followHeld, !userDragging,
                           anchoredUserMessageId != nil, anchoredReplyHeight > 0,
                           tailSpacerHeight <= 0 || !isAtBottom {
                            autoFollow = true
                        }
                        if autoFollow {
                            proxy.scrollTo("bottom-sentinel", anchor: .bottom)
                        }
                    }
                }
            }
            .overlay(alignment: .bottom) {
                // Out of the way while a found term is marked: the match can sit right under it.
                if !isAtBottom && findMark == nil {
                    Button {
                        anchoredUserMessageId = nil
                        followHeld = false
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

    /// Scrolls to a message picked from search and marks it for a moment. Runs in its own task: clearing the
    /// target changes the identifier of the task that noticed it, which would cancel the scroll before it ran.
    private func jump(to target: MessageScrollTarget, in ids: [String], proxy: ScrollViewProxy) {
        autoFollow = false
        anchoredUserMessageId = nil
        highlightedMessageId = target.find == nil ? target.messageId : nil
        findMark = target.find.map { FindMark(messageId: target.messageId, term: $0.term) }
        jumpTask?.cancel()
        jumpTask = Task { @MainActor in
            // One layout pass for a chat that has only just appeared.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            await bringIntoBeing(target.messageId, among: ids, proxy: proxy)
            guard !Task.isCancelled else { return }
            if let find = target.find {
                let block = find.block.map { ConversationFind.blockID(target.messageId, $0) }
                // Twice: rows built by the first scroll can move what is above the match.
                for _ in 0..<2 {
                    // What fits on screen goes a little above the middle. Something taller is scrolled to the
                    // match itself: the anchor that lines up the same fraction of both keeps it in view.
                    let height = heights.values[block ?? target.messageId] ?? .infinity
                    let anchor = UnitPoint(x: 0.5, y: height < viewportHeight * 0.6 ? 0.4 : find.position)
                    proxy.scrollTo(target.messageId, anchor: anchor)
                    if let block { proxy.scrollTo(block, anchor: anchor) }
                    try? await Task.sleep(for: .milliseconds(80))
                    guard !Task.isCancelled else { return }
                }
            } else {
                // Centred if it fits; centring something taller than the screen would open it in the middle.
                let height = heights.values[target.messageId] ?? .infinity
                withAnimation(reduceMotion ? nil : DSMotion.spring) {
                    proxy.scrollTo(target.messageId, anchor: height < viewportHeight * 0.8 ? .center : .top)
                }
            }
            if windowSession.router.pendingScrollTarget?.id == target.id {
                windowSession.router.pendingScrollTarget = nil
            }
            try? await Task.sleep(for: .seconds(target.find == nil ? 1.8 : 4))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.35)) {
                highlightedMessageId = nil
                findMark = nil
            }
        }
    }

    private func endJump() {
        jumpTask?.cancel()
        jumpTask = nil
        highlightedMessageId = nil
        findMark = nil
    }

    /// A lazy list only guesses where a row it has not built is, and the same scroll guesses the same way again.
    /// Stepping halfway from the nearest built row, then again, gets there.
    private func bringIntoBeing(_ id: String, among ids: [String], proxy: ScrollViewProxy) async {
        guard let goal = ids.firstIndex(of: id) else { return }
        for _ in 0..<12 {
            guard !builtRows.ids.contains(id), !Task.isCancelled else { return }
            let nearest = ids.indices
                .filter { builtRows.ids.contains(ids[$0]) }
                .min { abs($0 - goal) < abs($1 - goal) }
            let distance = (nearest ?? goal) - goal
            let step = abs(distance) > 3 ? goal + distance / 2 : goal
            proxy.scrollTo(ids[step], anchor: distance > 0 ? .top : .bottom)
            try? await Task.sleep(for: .milliseconds(50))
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

/// One row for a reply, live or stored. Keeping a single view across the end of a stream lets text that is
/// still fading in finish instead of snapping. Reading `live.reply` here keeps 60ms deltas in this leaf,
/// so they never invalidate historical message rows.
struct AssistantRow: View, Equatable {
    var sessionId: String
    var reply: AssistantMessage
    var live: ActiveStreamState?
    var isLast: Bool
    var streaming: Bool
    var busy: Bool
    var versions: MessageVersions?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.reply == rhs.reply && lhs.live === rhs.live && lhs.isLast == rhs.isLast
            && lhs.streaming == rhs.streaming && lhs.busy == rhs.busy && lhs.versions == rhs.versions
            && lhs.sessionId == rhs.sessionId
    }

    var body: some View {
        AssistantMessageView(
            sessionId: sessionId,
            message: live?.reply ?? reply,
            isLast: isLast,
            streaming: live != nil || streaming,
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

/// Slides a row in from `from` points to the side when it first appears; nil or 0 shows it in place. The start
/// is kept from the row's first build, as the list passes it only for the update that switched versions.
private struct SlideInOnAppear: ViewModifier {
    @State private var start: CGFloat
    @State private var settled = false

    init(from: CGFloat?) {
        _start = State(initialValue: from ?? 0)
    }

    func body(content: Content) -> some View {
        let moving = start != 0 && !settled
        content
            .offset(x: moving ? start : 0)
            .opacity(moving ? 0 : 1)
            .onAppear {
                guard start != 0, !settled else { return }
                withAnimation(.easeOut(duration: 0.28)) { settled = true }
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
