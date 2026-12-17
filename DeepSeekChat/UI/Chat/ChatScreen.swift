import SwiftUI

/// Primary conversation canvas using Apple Liquid Glass spatial hierarchy:
/// edge-to-edge editorial scroll content beneath floating translucent functional controls.
struct ChatScreen: View {
    private enum ExportFormat { case markdown, pdf }
    private struct ExportedChatFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @State private var exportedFile: ExportedChatFile?
    @State private var exportTempDir: URL?
    @State private var showFind = false
    @State private var screenWidth: CGFloat = 0
    @State private var longImageRequest: LongImageRequest?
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

    var body: some View {
        let sessionId = activeSessionId
        ZStack {
            Color.chatBackground.ignoresSafeArea()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { screenWidth = $0 }

            // One layout everywhere: the composer stays at the bottom, so it doesn't jump between welcome and chat.
            // The stable ZStack matters: with the bar attached to the `if`/`else` content itself, SwiftUI built a new
            // composer for each branch and the old ones fought the new one for the keyboard.
            ZStack { content(sessionId) }
                // minHeight 0: the list's top margin otherwise set a floor that pushed the composer under the
                // keyboard on short screens in landscape.
                .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                // Nothing scrolls up behind the title: cut at the top edge instead of painting the bar (see below).
                .clipShape(TopEdgeClip())
                .fadingBottomBar {
                    bottomDock(sessionId: sessionId)
                }

#if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-previewRemoteImageCheck") {
                Text("remoteImageRequests=\(debugRemoteImageRequests)")
                    .font(.caption2)
                    .opacity(0.02)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("debug.remoteImageRequestCount")
                    .onReceive(NotificationCenter.default.publisher(for: RemoteImageLoader.debugRequestRecordedNotification)) { _ in
                        debugRemoteImageRequests = RemoteImageLoader.shared.debugRequestCount
                    }
            }
#endif
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !store.saveErrors.isEmpty || router.showNotificationPrimer {
                noticeStrip
            }
        }
        .onChange(of: store.saveErrors.isEmpty) { _, isEmpty in
            if !isEmpty {
                AccessibilityNotification.Announcement(tr("sessionSaveFailed")).post()
            }
        }
        .navigationTitle(sessionId == nil ? tr("newChatTitle") : title)
        .navigationBarTitleDisplayMode(.inline)
        // The bar paints nothing of its own. A forced background came out grey in dark mode on iOS 26, kept the
        // list's large-title height after a back swipe and covered the conversation.
        .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
        .sheet(isPresented: $showFind) {
            if let sessionId, let session = store.session(sessionId) {
                FindInConversationSheet(session: session, locale: settings.locale) { hit, term in
                    router.jumpToMessage(
                        sessionId: sessionId, messageId: hit.messageId,
                        find: FindTarget(term: term, block: hit.block, position: hit.position)
                    )
                }
                .presentationDragIndicator(.visible)
            }
        }
        .sheet(item: $longImageRequest) { request in
            LongImagePreviewSheet(request: request, settings: settings) {
                router.messageSelection = nil
            }
        }
        .sheet(item: $exportedFile, onDismiss: {
            cleanupExportTempDir()
        }) { item in
            ActivityView(activityItems: [item.url])
                .ignoresSafeArea()
        }
        .toolbar {
            // A new chat has no title yet, so the title position is the model switcher: full name and chevron.
            if sessionId == nil {
                ToolbarItem(placement: .principal) {
                    Menu {
                        modelMenuItems(sessionId: nil)
                    } label: {
                        HStack(spacing: DSSpacing.xxs) {
                            Text(AppSettings.modelDisplayInfo(for: store.resolvedModel(for: nil)).name)
                                .font(DSFont.navTitle)
                                .foregroundStyle(Color.primaryText)
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Color.secondaryText)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel(AppSettings.modelDisplayInfo(for: store.resolvedModel(for: nil)).name)
                    .accessibilityIdentifier("chat.modelMenu")
                }
            }

            if let sessionId {
                // The title menu: the model (also shown as the subtitle) and the conversation's own actions
                // (rename, pin, system prompt, export, delete). Keeping them here leaves the trailing side with
                // only New chat, which long titles can no longer push into the overflow menu. Drawn here rather
                // than by the system so a newly named conversation can blur its title across.
                ToolbarItem(placement: .principal) {
                    Menu {
                        modelMenuItems(sessionId: sessionId)
                        Divider()
                        conversationMenuItems(sessionId: sessionId)
                    } label: {
                        SessionTitleLabel(
                            title: title, subtitle: modelShortName(for: sessionId), reduceMotion: reduceMotion
                        )
                        // A fixed width, clear of the buttons on both sides as the system title was (centred, so
                        // the wider side sets the space). The bar then never resizes the item when the title
                        // changes, and the label animates inside it.
                        .frame(width: max(120, screenWidth - 2 * (sizeClass == .regular ? 132 : 76)))
                    }
                    .accessibilityLabel(title)
                    .accessibilityValue(modelShortName(for: sessionId))
                    .accessibilityIdentifier("chat.titleMenu")
                }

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
                    Button {
                        container.windows.markFocused(windowSession)
                        container.readAloud.stop()
                        windowSession.activeSessionId = nil
                        store.setLastActiveFallback(nil)
                        windowSession.router.focusComposer()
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

    /// Standing notices, under the title bar. The strip is solid from edge to edge, so the conversation
    /// starts below it instead of showing around the cards.
    private var noticeStrip: some View {
        VStack(spacing: DSSpacing.xs) {
            if !store.saveErrors.isEmpty {
                NoticeCard(icon: .error, text: tr("sessionSaveFailed")) {
                    Button(tr("retry")) {
                        store.retrySave()
                    }
                }
            }

            if router.showNotificationPrimer {
                NoticeCard(
                    icon: .symbol("bell.badge"),
                    text: tr("notificationPrimerMessage"),
                    dismissLabel: tr("notificationPrimerDismiss"),
                    onDismiss: { router.showNotificationPrimer = false }
                ) {
                    Button(tr("notificationPrimerEnable")) {
                        Task {
                            _ = await container.notifications.requestProminentAuthorization()
                            router.showNotificationPrimer = false
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("chat.notificationPrimer")
            }
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.top, DSSpacing.xxs)
        .frame(maxWidth: .infinity)
        .background { Color.chatBackground }
    }

    /// Models offered for this chat: presets, models the API reported, and the current one.
    private func modelChoices(for sessionId: String?) -> [String] {
        var result = settings.offeredPresetModels
        for item in settings.availableModels where !result.contains(item) {
            result.append(item)
        }
        let current = store.resolvedModel(for: sessionId)
        if !result.contains(current) {
            result.append(current)
        }
        return result
    }

    private func modelShortName(for sessionId: String?) -> String {
        AppSettings.modelDisplayInfo(for: store.resolvedModel(for: sessionId)).shortName
    }

    @ViewBuilder
    private func modelMenuItems(sessionId: String?) -> some View {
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

        Button {
            showFind = true
        } label: {
            Label(tr("findInChat"), systemImage: "magnifyingglass")
        }
        .disabled(!canExport)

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
            Button {
                startImageSelection(sessionId)
            } label: {
                Label(tr("exportLongImage"), systemImage: "photo.on.rectangle")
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

    private func selectableIds(_ sessionId: String) -> [String] {
        guard let session = store.session(sessionId) else { return [] }
        return Branches.visibleMessages(session).compactMap { SnapshotItem($0, locale: settings.locale)?.id }
    }

    /// Starts picking messages for a long image, with the latest question and answer already ticked.
    private func startImageSelection(_ sessionId: String) {
        let ids = selectableIds(sessionId)
        dismissKeyboard()
        router.messageSelection = MessageSelection(sessionId: sessionId, ids: Set(ids.suffix(2)))
    }

    private func previewLongImage(_ sessionId: String) {
        guard let selection = router.messageSelection, let session = store.session(sessionId) else { return }
        let messages = Branches.visibleMessages(session).filter { selection.ids.contains($0.id) }
        longImageRequest = LongImageRequest(session: session, messages: messages)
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
            if let sessionId, router.messageSelection?.sessionId == sessionId {
                MessageSelectionBar(sessionId: sessionId, allIds: selectableIds(sessionId)) {
                    previewLongImage(sessionId)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                ChatInputBar(sessionId: sessionId)
            }
            // Shown once, on the new-chat screen; inside a conversation it only took space.
            if sessionId == nil {
                Text(tr("contentCaveat"))
                    .font(DSFont.caption)
                    .foregroundStyle(Color.secondaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    .padding(.horizontal, DSSpacing.lg)
            }
        }
        .padding(.top, DSSpacing.xs)
        .padding(.bottom, DSSpacing.xs)
        .animation(DSMotion.quickSpring, value: router.messageSelection == nil)
        .onChange(of: sessionId) { _, _ in
            // Selection belongs to one conversation; switching chats leaves selection mode.
            router.messageSelection = nil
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
func timeOfDayGreeting(for date: Date = Date()) -> String {
#if DEBUG
    if ProcessInfo.processInfo.arguments.contains("-previewShowcase") {
        return tr("greetingMorning")
    }
#endif
    let hour = Calendar.current.component(.hour, from: date)
    switch hour {
    case 5..<12: return tr("greetingMorning")
    case 12..<18: return tr("greetingAfternoon")
    default: return tr("greetingEvening")
    }
}

/// Welcome: brand mark and one greeting line, nothing else. Starter prompts are opt-in
/// (Settings › General) and then sit above the composer as plain text rows.
struct CompactWelcomeView: View {
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @State private var usedCount = 0

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: DSSpacing.lg)
                    VStack(spacing: DSSpacing.lg) {
                        VitroBrandMark(size: 48)
                        Text(timeOfDayGreeting())
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.primaryText)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("welcome.greeting")
                    }
                    Spacer(minLength: DSSpacing.lg)
                    if !prompts.isEmpty {
                        // Indented to line up with the text inside the composer below.
                        promptRows
                            .padding(.horizontal, DSSpacing.sm)
                    }
                }
                .padding(.horizontal, DSSpacing.xl)
                .frame(maxWidth: 560)
                // Without prompts the mark sits slightly above center.
                .frame(maxWidth: .infinity, minHeight: proxy.size.height * (prompts.isEmpty ? 0.9 : 1))
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .onTapGesture { dismissKeyboard() }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private var prompts: [String] {
        guard container.settings.showQuickPrompts, container.settings.hasAPIKey else { return [] }
        return Array(container.settings.quickPrompts
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .prefix(6))
    }

    private var promptRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(prompts.enumerated()), id: \.offset) { index, prompt in
                Button {
                    use(prompt)
                } label: {
                    Text(prompt)
                        .font(.subheadline)
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(TactileScaleButtonStyle(scale: 0.98))
                .accessibilityIdentifier("welcome.quickPrompt.\(index)")
            }
        }
        .sensoryFeedback(.selection, trigger: usedCount)
    }

    private func use(_ prompt: String) {
        let key = windowSession.draftKey(for: nil)
        let existing = container.drafts.draft(for: key).text
        let body = prompt.hasSuffix("\n") || prompt.hasSuffix(" ") ? prompt : prompt + "\n"
        container.drafts.setText(existing.isEmpty ? body : body + existing, for: key)
        usedCount += 1
        windowSession.router.focusComposer()
    }
}

@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

/// The conversation's title over its model, with the title menu's chevron. A new title blurs in over the old.
private struct SessionTitleLabel: View {
    var title: String
    var subtitle: String
    var reduceMotion: Bool

    var body: some View {
        HStack(spacing: DSSpacing.xs) {
            VStack(spacing: 0) {
                ZStack {
                    Text(title)
                        .font(DSFont.navTitle)
                        .foregroundStyle(Color.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .id(title)
                        .transition(reduceMotion ? .identity : .blurSwap)
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                }
            }
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.bold))
                .fixedSize()
                .foregroundStyle(Color.secondaryText)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Color.secondaryText.opacity(0.18)))
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
        // The whole label, so the chevron slides to the new title's end instead of jumping.
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: title)
    }
}
