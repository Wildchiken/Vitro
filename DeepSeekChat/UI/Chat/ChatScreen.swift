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

    var body: some View {
        let sessionId = activeSessionId
        ZStack {
            Color.chatBackground.ignoresSafeArea()

            // One layout everywhere: the composer stays at the bottom, so it doesn't jump between welcome and chat.
            content(sessionId)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom, spacing: 0) {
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
                    let cardShape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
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

            if sessionId == nil {
                // Same two-button capsule as in a conversation, dimmed: the top bar keeps one shape
                // whether or not a chat is open.
                ToolbarItem(placement: .topBarTrailing) {
                    Button {} label: { Image(systemName: "ellipsis") }
                        .disabled(true)
                        .accessibilityLabel(tr("conversationActions"))
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {} label: { Image(systemName: "square.and.pencil") }
                        .disabled(true)
                        .accessibilityLabel(tr("newChat"))
                }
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
        let cardShape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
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
                    _ = await container.notifications.requestProminentAuthorization()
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
            // One line only: the model is the title; the chat's own title lives in the drawer.
            HStack(spacing: 4) {
                Text(info.shortName)
                    .font(DSFont.navTitle)
                    .foregroundStyle(Color.primaryText)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .imageScale(.small)
                    .foregroundStyle(Color.secondaryText)
            }
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .frame(maxWidth: maxW)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .frame(maxWidth: maxW)
        .tint(nil)
        .sensoryFeedback(.selection, trigger: activeModel)
        // The chat title is no longer shown here, so VoiceOver reads only what is on screen.
        .accessibilityLabel(activeName)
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
            ChatInputBar(sessionId: sessionId)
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

/// Welcome: brand mark and one greeting line, nothing else (design spec).
struct CompactWelcomeView: View {
    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: DSSpacing.md) {
                    VitroBrandMark(size: 44)
                    Text(timeOfDayGreeting())
                        .font(DSFont.title)
                        .foregroundStyle(Color.primaryText)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("welcome.greeting")
                }
                .padding(.horizontal, DSSpacing.lg)
                // Slightly above center, like the spec mockup.
                .frame(maxWidth: .infinity, minHeight: proxy.size.height * 0.85)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
            .scrollIndicators(.hidden)
            .onTapGesture { dismissKeyboard() }
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

@MainActor
func dismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
