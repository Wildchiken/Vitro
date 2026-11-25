import SwiftUI

/// Primary conversation canvas using Apple Liquid Glass spatial hierarchy:
/// edge-to-edge editorial scroll content beneath floating translucent functional controls.
struct ChatScreen: View {
    private enum ExportFormat { case markdown, pdf }
    private struct ExportedChatFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    var showsDrawerButton: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @State private var exportedFile: ExportedChatFile?
    @State private var exportTempDir: URL?
    @State private var screenWidth: CGFloat = 393
#if DEBUG
    @State private var debugRemoteImageRequests = RemoteImageLoader.shared.debugRequestCount
#endif

    private var store: ChatStore { container.chatStore }
    private var router: AppRouter { windowSession.router }
    private var settings: AppSettings { container.settings }
    private var activeSessionId: String? { windowSession.activeSessionId }

    private var title: String {
        guard let id = activeSessionId, let summary = store.sessions.first(where: { $0.id == id }) else {
            return tr("newChat")
        }
        return summary.title.isEmpty ? tr("untitledChat") : summary.title
    }

    private var currentSummary: SessionSummary? {
        guard let id = activeSessionId else { return nil }
        return store.sessions.first { $0.id == id }
    }

    private func modelChoices(for sessionId: String?) -> [String] {
        var result = AppSettings.presetModels
        for item in settings.availableModels where !result.contains(item) {
            result.append(item)
        }
        let current = store.resolvedModel(for: sessionId)
        if !result.contains(current) {
            result.append(current)
        }
        return result
    }

    private var isCenteredWelcomeLayout: Bool {
        activeSessionId == nil && sizeClass == .regular
    }

    var body: some View {
        let sessionId = activeSessionId
        ZStack {
            Color.chatBackground.ignoresSafeArea()

            if isCenteredWelcomeLayout {
                CenteredWelcomeScreen()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                content(sessionId)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        bottomDock(sessionId: sessionId)
                    }
            }

#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-previewRemoteImageCheck") {
                Color.clear
                    .frame(width: 2, height: 2)
                    .allowsHitTesting(false)
                    .accessibilityElement()
                    .accessibilityIdentifier("debug.remoteImageRequestCount")
                    .accessibilityLabel("remoteImageRequests=\(debugRemoteImageRequests)")
                    .onReceive(NotificationCenter.default.publisher(for: RemoteImageLoader.debugRequestRecordedNotification)) { _ in
                        debugRemoteImageRequests = RemoteImageLoader.shared.debugRequestCount
                    }
            }
#endif
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            CGSize(width: proxy.size.width, height: proxy.frame(in: .global).minY)
        } action: { size in
            if abs(screenWidth - size.width) > 1, size.width > 0 {
                screenWidth = size.width
            }
            if abs(router.topChromeBottomY - size.height) > 0.5 {
                router.topChromeBottomY = size.height
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: DSSpacing.xs) {
                if !store.saveErrors.isEmpty {
                    let cardShape = RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                    HStack(spacing: DSSpacing.sm) {
                        DSIconView(icon: .warning, relativeTo: .footnote, size: 14)
                            .foregroundStyle(Color.errorText)
                        Text(tr("sessionSaveFailed"))
                            .font(DSFont.caption)
                            .foregroundStyle(Color.primaryText)
                            .lineLimit(2)
                        Spacer(minLength: DSSpacing.xxs)
                        Button(tr("retry")) {
                            store.retrySave()
                        }
                        .font(DSFont.caption.weight(.semibold))
                        .foregroundStyle(Color.brandText)
                    }
                    .padding(.horizontal, DSSpacing.md + 2)
                    .padding(.vertical, DSSpacing.sm)
                    .background(Color.errorFill, in: cardShape)
                    .background(Color.chatBackground, in: cardShape)
                    .overlay(cardShape.stroke(Color.errorText.opacity(0.28), lineWidth: 1))
                    .padding(.horizontal, DSSpacing.lg)
                    .padding(.top, DSSpacing.xxs)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if router.showNotificationPrimer {
                    notificationPrimerBanner
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .onChange(of: store.saveErrors.isEmpty) { _, isEmpty in
            if !isEmpty {
                AccessibilityNotification.Announcement(tr("sessionSaveFailed")).post()
            }
        }
        .navigationTitle(sessionId == nil ? tr("appTitle") : title)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $exportedFile, onDismiss: {
            cleanupExportTempDir()
        }) { item in
            ActivityView(activityItems: [item.url])
                .ignoresSafeArea()
        }
        .toolbar {
            if showsDrawerButton {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        withAnimation(DSMotion.spring) { router.drawerOpen = true }
                    } label: {
                        Image(systemName: "line.3.horizontal")
                            .foregroundStyle(Color.primaryText)
                    }
                    .accessibilityLabel(tr("expandSidebarButton"))
                    .accessibilityIdentifier("chat.openDrawerButton")
                }
            }

            ToolbarItem(placement: .principal) {
                modelMenuTitle(sessionId: sessionId)
            }

            if let sessionId {
                if sizeClass == .regular, let markdown = store.exportMarkdown(for: sessionId) {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: markdown, subject: Text(title)) {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(Color.primaryText)
                        }
                        .tint(Color.primaryText)
                        .accessibilityLabel(tr("share"))
                        .accessibilityIdentifier("chat.shareButton")
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        conversationMenuItems(sessionId: sessionId)
                    } label: {
                        Image(systemName: "ellipsis")
                            .foregroundStyle(Color.primaryText)
                    }
                    .tint(nil)
                    .accessibilityLabel(tr("conversationActions"))
                    .accessibilityIdentifier("chat.moreMenu")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        container.windows.markFocused(windowSession)
                        container.readAloud.stop()
                        windowSession.activeSessionId = nil
                        store.setLastActiveFallback(nil)
                    } label: {
                        Image(systemName: "square.and.pencil")
                            .foregroundStyle(store.importingHistory ? Color.tertiaryText : Color.primaryText)
                    }
                    .disabled(store.importingHistory)
                    .accessibilityLabel(tr("newChat"))
                    .accessibilityIdentifier("chat.newChatButton")
                }
            }
        }
    }

    private var notificationPrimerBanner: some View {
        let cardShape = RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
        return HStack(spacing: DSSpacing.sm) {
            Image(systemName: "bell.badge")
                .font(DSFont.rowTitle)
                .foregroundStyle(Color.brandText)
                .accessibilityHidden(true)

            Text(tr("notificationPrimerMessage"))
                .font(DSFont.caption)
                .foregroundStyle(Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: DSSpacing.xxs)

            Button(tr("notificationPrimerEnable")) {
                Task {
                    _ = await BackgroundGenerationManager.shared.requestProminentAuthorization()
                    router.showNotificationPrimer = false
                }
            }
            .font(DSFont.caption.weight(.semibold))
            .foregroundStyle(Color.brandText)

            Button {
                router.showNotificationPrimer = false
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.secondaryText)
                    .frame(minWidth: 28, minHeight: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(tr("notificationPrimerDismiss"))
        }
        .padding(.horizontal, DSSpacing.md + 2)
        .padding(.vertical, DSSpacing.sm)
        .background(Color.elevatedFill, in: cardShape)
        .overlay(cardShape.stroke(Color.hairline, lineWidth: 0.75))
        .padding(.horizontal, DSSpacing.lg)
        .padding(.top, DSSpacing.xxs)
        .accessibilityIdentifier("chat.notificationPrimer")
    }

    private func principalMaxWidth(hasSession: Bool) -> CGFloat {
        if sizeClass == .regular {
            return min(380, max(180, screenWidth - 360))
        }
        return hasSession ? max(100, screenWidth - 252) : max(160, screenWidth - 136)
    }

    private func modelMenuTitle(sessionId: String?) -> some View {
        let activeModel = store.resolvedModel(for: sessionId)
        let info = AppSettings.modelDisplayInfo(for: activeModel)
        let activeName = info.name
        let displayModelName = dynamicTypeSize.isAccessibilitySize ? info.shortName : info.name
        let hasSession = sessionId != nil
        let maxW = principalMaxWidth(hasSession: hasSession)

        return Menu {
            Picker(tr("switchModel"), selection: Binding(
                get: { store.resolvedModel(for: sessionId) },
                set: { newModel in
                    if let sessionId {
                        store.setSessionModel(sessionId, model: newModel)
                    } else {
                        settings.model = newModel
                    }
                }
            )) {
                ForEach(modelChoices(for: sessionId), id: \.self) { id in
                    Text(AppSettings.modelDisplayInfo(for: id).name).tag(id)
                }
            }
        } label: {
            Group {
                if hasSession {
                    VStack(spacing: 1) {
                        Text(title)
                            .font(DSFont.navTitle)
                            .foregroundStyle(Color.primaryText)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: 3) {
                            Text(displayModelName)
                                .font(.caption)
                                .foregroundStyle(Color.secondaryText)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Color.tertiaryText)
                        }
                    }
                } else {
                    HStack(spacing: 4) {
                        Text(displayModelName)
                            .font(DSFont.navTitle)
                            .foregroundStyle(Color.primaryText)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.secondaryText)
                    }
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(maxWidth: maxW)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .frame(maxWidth: maxW)
        .tint(nil)
        .sensoryFeedback(.selection, trigger: activeModel)
        .accessibilityLabel(hasSession ? "\(title), \(activeName)" : activeName)
        .accessibilityHint(tr("switchModel"))
        .accessibilityIdentifier("chat.modelMenu")
    }

    @ViewBuilder
    private func conversationMenuItems(sessionId: String) -> some View {
        let canExport = store.session(sessionId) != nil
        let presets = AppSettings.systemPromptPresets(for: settings.locale)
        let presetValues = Set(presets.map(\.prompt))
        let systemPromptSelection = Binding<String?>(
            get: { store.session(sessionId)?.systemPrompt },
            set: { store.setSessionSystemPrompt(sessionId, prompt: $0) }
        )

        if let summary = currentSummary {
            Button {
                router.renameTarget = summary
            } label: {
                Label(tr("sessionItemMenuRenameOption"), systemImage: "pencil")
            }

            Button {
                store.togglePin(summary.id)
            } label: {
                Label(
                    tr(summary.pinned ? "unpinSession" : "pinSession"),
                    systemImage: summary.pinned ? "pin.slash" : "pin"
                )
            }
        }

        Picker(selection: systemPromptSelection) {
            Text(tr("systemPromptFollowGlobal")).tag(Optional<String>.none)
            ForEach(presets) { preset in
                Text(tr(preset.titleKey)).tag(Optional<String>.some(preset.prompt))
            }
            if let custom = systemPromptSelection.wrappedValue, !presetValues.contains(custom) {
                Text(custom)
                    .lineLimit(1)
                    .tag(Optional<String>.some(custom))
            }
        } label: {
            Label(tr("systemPromptTitle"), systemImage: "text.bubble")
        }
        .pickerStyle(.menu)

        Menu {
            if sizeClass != .regular, let markdown = store.exportMarkdown(for: sessionId) {
                ShareLink(item: markdown, subject: Text(title)) {
                    Label(tr("share"), systemImage: "square.and.arrow.up")
                }
            }
            Button {
                if let md = store.exportMarkdown(for: sessionId) {
                    UIPasteboard.general.string = md
                    windowSession.toast.show(tr("conversationCopied"), style: .success)
                }
            } label: {
                Label(tr("copyConversation"), systemImage: "doc.on.doc")
            }
            Button {
                exportConversation(sessionId, as: .markdown)
            } label: {
                Label(tr("exportMarkdownFile"), systemImage: "doc.plaintext")
            }
            Button {
                exportConversation(sessionId, as: .pdf)
            } label: {
                Label(tr("exportPDF"), systemImage: "doc.richtext")
            }
        } label: {
            Label(tr("exportConversation"), systemImage: "square.and.arrow.up")
        }
        .disabled(!canExport)

        if let summary = currentSummary {
            Divider()
            Button(role: .destructive) {
                router.deleteTarget = summary
            } label: {
                Label(tr("delete"), systemImage: "trash")
            }
        }
    }

    private func exportConversation(_ sessionId: String?, as format: ExportFormat) {
        guard let sessionId, let session = store.exportSessionSnapshot(for: sessionId) else { return }
        cleanupExportTempDir()
        do {
            let url = switch format {
            case .markdown:
                try ConversationPDFExporter.writeMarkdownFile(for: session, locale: settings.locale)
            case .pdf:
                try ConversationPDFExporter.writePDFFile(for: session, locale: settings.locale)
            }
            exportTempDir = url.deletingLastPathComponent()
            exportedFile = ExportedChatFile(url: url)
        } catch {
            windowSession.toast.show(tr("exportFailed"), style: .error)
        }
    }

    private func cleanupExportTempDir() {
        if let dir = exportTempDir {
            exportTempDir = nil
            try? FileManager.default.removeItem(at: dir)
        }
    }

    @ViewBuilder
    private func bottomDock(sessionId: String?) -> some View {
        VStack(spacing: DSSpacing.xs) {
            ChatInputBar(sessionId: sessionId, isCenteredWelcome: false)
            if sessionId == nil && !dynamicTypeSize.isAccessibilitySize {
                Text(tr("contentCaveat"))
                    .font(DSFont.caption)
                    .foregroundStyle(Color.tertiaryText)
                    .multilineTextAlignment(.center)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(.horizontal, DSSpacing.lg)
            }
        }
        .padding(.top, DSSpacing.xs)
        .padding(.bottom, DSSpacing.xs)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            if abs(router.bottomDockHeight - height) > 0.5 {
                router.bottomDockHeight = height
            }
        }
        .onDisappear {
            router.bottomDockHeight = 0
        }
    }

    @ViewBuilder
    private func content(_ sessionId: String?) -> some View {
        if let sessionId {
            if let session = store.session(sessionId) {
                MessageListView(session: session)
                    .id(sessionId)
            } else if store.loadErrors.contains(sessionId) {
                VStack(spacing: 12) {
                    Text(tr("sessionLoadFailed"))
                        .font(.subheadline)
                        .foregroundStyle(Color.secondaryText)
                    Button(tr("retry")) { store.retryLoad(sessionId) }
                        .glassButtonStyle()
                }
            } else {
                ProgressView(tr("sessionLoading"))
            }
        } else {
            CompactWelcomeView()
        }
    }
}

// MARK: - Welcome Views

@MainActor
private func timeOfDayGreeting(for date: Date = Date()) -> String {
    let hour = Calendar.current.component(.hour, from: date)
    switch hour {
    case 5..<12: return tr("greetingMorning")
    case 12..<18: return tr("greetingAfternoon")
    default: return tr("greetingEvening")
    }
}

/// Compact / portrait welcome: serene hero and optional real example questions when ready.
private struct CompactWelcomeView: View {
    @Environment(\.appContainer) private var container
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var settings: AppSettings { container.settings }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: DSSpacing.xl)

                    VStack(spacing: DSSpacing.md + 2) {
                        VitroBrandMark(size: 44)

                        Text(timeOfDayGreeting())
                            .font(DSFont.title)
                            .tracking(-0.4)
                            .foregroundStyle(Color.primaryText)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, DSSpacing.lg)
                    .ignoresSafeArea(.keyboard, edges: .bottom)

                    Spacer(minLength: DSSpacing.xl)

                    if settings.hasAPIKey {
                        ExampleQuestionsView()
                            .padding(.horizontal, DSSpacing.lg)
                            .padding(.bottom, DSSpacing.xs)
                    } else {
                        Spacer(minLength: DSSpacing.xl)
                    }

                    if dynamicTypeSize.isAccessibilitySize {
                        Text(tr("contentCaveat"))
                            .font(DSFont.caption)
                            .foregroundStyle(Color.tertiaryText)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                            .padding(.horizontal, DSSpacing.lg)
                            .padding(.top, DSSpacing.md)
                            .padding(.bottom, DSSpacing.sm)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                .padding(.bottom, DSSpacing.sm)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .softScrollEdges(.all)
            .onTapGesture { dismissKeyboard() }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

/// Regular-width welcome (iPad / wide layout): pairs calm greeting and centered composer.
private struct CenteredWelcomeScreen: View {
    @Environment(\.appContainer) private var container
    private var settings: AppSettings { container.settings }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: DSSpacing.xl)

                    VStack(spacing: DSSpacing.xl) {
                        HStack(spacing: DSSpacing.sm + 2) {
                            VitroBrandMark(size: 38)
                            Text(timeOfDayGreeting())
                                .font(DSFont.title)
                                .tracking(-0.4)
                                .foregroundStyle(Color.primaryText)
                        }
                        .multilineTextAlignment(.center)

                        ChatInputBar(sessionId: nil, isCenteredWelcome: true)

                        if settings.hasAPIKey {
                            ExampleQuestionsView()
                        }
                    }
                    .frame(maxWidth: DSLayout.readableWidth)
                    .padding(.horizontal, DSSpacing.lg)

                    Spacer(minLength: DSSpacing.xl)

                    Text(tr("contentCaveat"))
                        .font(DSFont.caption)
                        .foregroundStyle(Color.tertiaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .padding(.horizontal, DSSpacing.lg)
                        .padding(.bottom, DSSpacing.md + 2)
                }
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .contentShape(Rectangle())
            .onTapGesture { dismissKeyboard() }
        }
    }
}

private struct ExampleQuestionsView: View {
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct PromptItem: Identifiable {
        let icon: String
        let key: String
        var id: String { key }
    }

    private let items: [PromptItem] = [
        PromptItem(icon: "atom", key: "examplePrompt1"),
        PromptItem(icon: "swift", key: "examplePrompt2"),
        PromptItem(icon: "map", key: "examplePrompt3"),
        PromptItem(icon: "checklist", key: "examplePrompt4")
    ]

    private var useSingleColumn: Bool {
        dynamicTypeSize.isAccessibilitySize
    }

    private var visibleItems: [PromptItem] {
        horizontalSizeClass == .regular ? Array(items.prefix(3)) : items
    }

    private var columns: [GridItem] {
        let count = useSingleColumn ? 1 : (horizontalSizeClass == .regular ? 3 : 2)
        return Array(repeating: GridItem(.flexible(), spacing: DSSpacing.sm, alignment: .top), count: count)
    }

    var body: some View {
        if useSingleColumn {
            VStack(spacing: DSSpacing.sm) {
                ForEach(visibleItems) { item in
                    cardButton(for: item)
                }
            }
        } else {
            LazyVGrid(columns: columns, spacing: DSSpacing.sm) {
                ForEach(visibleItems) { item in
                    cardButton(for: item)
                }
            }
        }
    }

    private func cardButton(for item: PromptItem) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                container.drafts.setText(tr(item.key), for: windowSession.activeNewChatDraftKey)
            }
            windowSession.router.focusComposer()
        } label: {
            VStack(alignment: .leading, spacing: DSSpacing.xs) {
                Image(systemName: item.icon)
                    .font(DSFont.meta.weight(.medium))
                    .foregroundStyle(Color.secondaryText)
                    .accessibilityHidden(true)

                Text(tr(item.key))
                    .font(DSFont.meta)
                    .foregroundStyle(Color.primaryText)
                    .lineLimit(useSingleColumn ? nil : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(DSSpacing.md)
            .frame(maxWidth: .infinity, maxHeight: useSingleColumn ? nil : .infinity, alignment: .topLeading)
            .elevatedSurface(in: RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous))
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .accessibilityIdentifier("welcome.exampleCard.\(item.key)")
    }
}

@MainActor
private func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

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
                LazyVStack(alignment: .leading, spacing: 0) {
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
                                RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
                                    .fill(Color.brand.opacity(0.08))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: DSRadius.md, style: .continuous)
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
        if case .user = path[index - 1], case .assistant = path[index] {
            return DSSpacing.lg
        }
        return DSSpacing.xxl
    }
}

private struct ScrollTargetKey: Equatable {
    var targetId: UUID?
    var sessionId: String
    var messageCount: Int
}

private struct MessagePathKey: Equatable {
    var count: Int
    var lastId: String?
}

/// Isolated streaming leaf row so 60ms deltas never invalidate historical message rows.
private struct StreamingAssistantRow: View {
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
private struct StreamAutoScrollProbe: View {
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
