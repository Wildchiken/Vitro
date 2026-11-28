import SwiftUI
import UIKit

/// Chat list: `NavigationSplitView` sidebar on regular width, push drawer (`PushDrawerContainer`) on compact width.
struct SidebarView: View {
    private struct ShareableConversation: Identifiable {
        let id = UUID()
        let title: String
        let markdown: String
    }

    var isSplitSidebar = false
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var isSearchPresented = false
    @FocusState private var searchFieldFocused: Bool
    @ScaledMetric(relativeTo: .body) private var scaledControlSize: CGFloat = 40
    @State private var shareItem: ShareableConversation?
    var onSelect: () -> Void = {}

    private var store: ChatStore { container.chatStore }
    private var router: AppRouter { windowSession.router }
    private var settings: AppSettings { container.settings }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// Search field height and new-chat circle: 40 pt at default size, capped so AX sizes keep the row.
    private var drawerControlSize: CGFloat { min(max(scaledControlSize, 40), 60) }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearchActive: Bool { !trimmedQuery.isEmpty }

    private var filtered: [SessionSummary] {
        guard isSearchActive else { return store.sessions }
        if let resultIds = store.searchResultIds {
            let byId = Dictionary(store.sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return resultIds.compactMap { byId[$0] }
        }
        return store.sessions.filter {
            ($0.title.isEmpty ? tr("untitledChat") : $0.title).localizedCaseInsensitiveContains(trimmedQuery)
        }
    }

    private var sessionSelection: Binding<String?> {
        Binding(
            get: { windowSession.activeSessionId },
            set: { newId in
                guard !store.importingHistory, let newId else { return }
                selectSession(newId)
                onSelect()
            }
        )
    }

    var body: some View {
        Group {
            if isSplitSidebar {
                splitContent
            } else {
                drawerContent
            }
        }
        .task {
            if let initial = router.initialSidebarSearchQuery {
                router.initialSidebarSearchQuery = nil
                query = initial
                store.updateSearchQuery(initial, debounce: .zero)
            }
        }
        .onChange(of: query) { _, newValue in
            store.updateSearchQuery(newValue)
        }
        .onChange(of: router.sidebarSearchFocusRequest) { _, _ in
            Task { @MainActor in
                await Task.yield()
                if isSplitSidebar {
                    isSearchPresented = true
                } else {
                    searchFieldFocused = true
                }
            }
        }
        .sheet(item: $shareItem) { item in
            ActivityView(activityItems: [item.markdown])
                .ignoresSafeArea()
        }
    }

    private func selectSession(_ sessionId: String, focusingMessage messageId: String? = nil) {
        container.windows.markFocused(windowSession)
        if let messageId {
            store.select(sessionId, focusingMessage: messageId)
            router.jumpToMessage(sessionId: sessionId, messageId: messageId)
        } else {
            store.touch(sessionId)
            store.ensureLoaded(sessionId)
            store.setLastActiveFallback(sessionId)
        }
        windowSession.activeSessionId = sessionId
    }

    /// iPad split sidebar: system large title and sidebar search field. New chat lives only in the
    /// detail toolbar, which stays visible whether or not the sidebar is shown.
    private var splitContent: some View {
        VStack(spacing: 0) {
            list
            accountFooter
        }
        .navigationTitle(tr("appTitle"))
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $query, isPresented: $isSearchPresented, placement: .sidebar, prompt: tr("searchSessions"))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
    }

    /// iPhone drawer: no title bar; search field and new-chat button share the top row.
    private var drawerContent: some View {
        VStack(spacing: 0) {
            drawerHeader
            list
            accountFooter
        }
        .background(Color.sidebarBackground.ignoresSafeArea())
    }

    private var drawerHeader: some View {
        HStack(spacing: DSSpacing.sm) {
            HStack(spacing: DSSpacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.secondaryText)
                    .accessibilityHidden(true)
                TextField(tr("searchSessions"), text: $query)
                    .focused($searchFieldFocused)
                    .submitLabel(.search)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("sidebar.searchField")
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.tertiaryText)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("clearSearch"))
                }
            }
            .font(DSFont.body)
            .padding(.horizontal, DSSpacing.md)
            .frame(minHeight: drawerControlSize)
            .background(Color.subtleFill, in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))

            if searchFieldFocused {
                Button(tr("cancel")) {
                    query = ""
                    searchFieldFocused = false
                }
                .font(DSFont.body)
                .foregroundStyle(Color.brandText)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                newChatButton
                    .font(.body)
                    .frame(width: drawerControlSize, height: drawerControlSize)
                    .floatingGlass(in: Circle(), interactive: true)
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.2), value: searchFieldFocused)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.horizontal, DSSpacing.lg)
        .padding(.top, DSSpacing.sm)
        .padding(.bottom, DSSpacing.xs)
    }

    private var newChatButton: some View {
        Button {
            container.windows.markFocused(windowSession)
            container.readAloud.stop()
            windowSession.activeSessionId = nil
            store.setLastActiveFallback(nil)
            onSelect()
        } label: {
            Image(systemName: "square.and.pencil")
                .foregroundStyle(store.importingHistory ? Color.tertiaryText : Color.primaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .disabled(store.importingHistory)
        .accessibilityLabel(tr("newChat"))
        .accessibilityIdentifier("sidebar.newChatButton")
    }

    private var accountFooter: some View {
        let balanceSubtitle = accountSubtitle(settings: settings)
        return Button {
            router.openSettings()
        } label: {
            HStack(spacing: DSSpacing.md) {
                ZStack(alignment: .topTrailing) {
                    Circle()
                        .fill(Color.subtleFill)
                        .frame(width: 32, height: 32)
                        .overlay {
                            Image(systemName: "key")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Color.secondaryText)
                        }
                    if !settings.hasAPIKey {
                        Circle()
                            .fill(Color.errorText)
                            .frame(width: 8, height: 8)
                            .offset(x: 1, y: -1)
                    }
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(settings.activeProfile.name)
                        .font(DSFont.rowTitle)
                        .foregroundStyle(Color.primaryText)
                        .lineLimit(1)
                    Text(balanceSubtitle)
                        .font(DSFont.caption)
                        .foregroundStyle(settings.hasAPIKey ? Color.secondaryText : Color.errorText)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "gearshape")
                    .font(.body)
                    .foregroundStyle(Color.secondaryText)
            }
            .padding(.horizontal, DSSpacing.lg)
            .padding(.vertical, DSSpacing.sm + 2)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .background(Color.sidebarBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.hairline).frame(height: 0.5)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityLabel(tr("settings"))
        .accessibilityValue("\(settings.activeProfile.name), \(balanceSubtitle)")
        .accessibilityIdentifier("sidebar.settingsButton")
        .task(id: "\(settings.activeProfileId)|\(settings.hasAPIKey)|\(settings.apiBaseURL)") {
            await refreshBalanceIfNeeded()
        }
    }

    private func accountSubtitle(settings: AppSettings) -> String {
        guard settings.hasAPIKey else {
            return tr("apiKeyNotConfigured")
        }
        if let balance = settings.accountBalance?.formattedDisplay {
            return tr("accountBalanceFormat", ["amount": balance])
        }
        if let host = URL(string: settings.apiConfig.origin)?.host, !host.isEmpty {
            return host
        }
        return tr("apiKeyVerified")
    }

    private func refreshBalanceIfNeeded() async {
        guard settings.hasAPIKey, settings.accountBalance == nil, !settings.isLoadingBalance else { return }
        settings.isLoadingBalance = true
        defer { settings.isLoadingBalance = false }
        if let balance = try? await container.client.fetchBalance(settings.apiConfig) {
            settings.accountBalance = balance
        }
    }

    @ViewBuilder
    private var list: some View {
        if !store.ready && store.initError {
            ContentUnavailableView {
                Label(tr("sessionListLoadFailedTitle"), systemImage: "exclamationmark.triangle")
            } description: {
                Text(tr("sessionListLoadFailed"))
            } actions: {
                Button(tr("retry")) { Task { await store.initialize() } }
                    .buttonStyle(.borderedProminent)
                    .tint(Color.brand)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !store.ready {
            ProgressView(tr("sessionLoading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.sessions.isEmpty {
            Text(tr("noSessionsYet"))
                .font(DSFont.rowTitle)
                .foregroundStyle(Color.secondaryText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSearchActive && filtered.isEmpty && !store.isSearching {
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSearchActive {
            List {
                Section {
                    ForEach(filtered) { session in
                        compactRowStyled(
                            searchResultRow(session, searchHit: store.searchHits[session.id]),
                            isSelected: false
                        )
                    }
                } header: {
                    HStack(spacing: DSSpacing.xs) {
                        Text(tr("searchResultsHeader", ["count": String(filtered.count)]))
                        if store.isSearching {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .font(DSFont.meta)
                    .foregroundStyle(Color.secondaryText)
                    .textCase(nil)
                    .padding(.leading, isSplitSidebar ? 0 : DSSpacing.sm)
                }
            }
            .modifier(SidebarListChromeModifier(isSplitSidebar: isSplitSidebar))
        } else {
            let groups = SessionGroups.group(filtered)
            List(selection: sessionSelection) {
                ForEach(groups) { group in
                    if isSplitSidebar {
                        Section {
                            sessionRows(group.sessions)
                        } header: {
                            Text(group.label)
                                .font(DSFont.meta)
                                .foregroundStyle(Color.secondaryText)
                                .textCase(nil)
                        }
                    } else {
                        drawerSectionHeader(group.label, isFirst: group.id == groups.first?.id)
                        sessionRows(group.sessions)
                    }
                }
            }
            .modifier(SidebarListChromeModifier(isSplitSidebar: isSplitSidebar))
        }
    }

    private func sessionRows(_ sessions: [SessionSummary]) -> some View {
        ForEach(sessions) { session in
            compactRowStyled(
                sessionRow(session),
                isSelected: windowSession.activeSessionId == session.id
            )
            .tag(session.id)
        }
    }

    /// Drawer group label drawn as a plain row so its spacing and inset match the rows (footnote, secondary).
    private func drawerSectionHeader(_ label: String, isFirst: Bool) -> some View {
        Text(label)
            .font(DSFont.meta)
            .foregroundStyle(Color.secondaryText)
            .padding(.top, isFirst ? DSSpacing.xxs : DSSpacing.lg)
            .padding(.bottom, DSSpacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowInsets(EdgeInsets(top: 0, leading: DSSpacing.xl, bottom: 0, trailing: DSSpacing.xl))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func compactRowStyled<Row: View>(_ row: Row, isSelected: Bool) -> some View {
        if isSplitSidebar {
            row
        } else {
            row
                .listRowInsets(EdgeInsets(top: 0, leading: DSSpacing.xl, bottom: 0, trailing: DSSpacing.xl))
                .listRowSeparator(.hidden)
                .listRowBackground(
                    RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                        .fill(isSelected ? Color.sidebarActive : Color.clear)
                        .padding(.horizontal, DSSpacing.md)
                )
        }
    }

    /// One line per chat: title plus a spinner while it is generating. Snippets appear only in search results.
    private func sessionRow(_ session: SessionSummary) -> some View {
        HStack(spacing: DSSpacing.sm) {
            Text(session.title.isEmpty ? tr("untitledChat") : session.title)
                .font(DSFont.body)
                .foregroundStyle(Color.primaryText)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
            if store.isStreaming(session.id) {
                ProgressView().controlSize(.mini)
            }
        }
        .frame(minHeight: isSplitSidebar ? nil : 44)
        .contentShape(Rectangle())
        .simultaneousGesture(
            TapGesture().onEnded {
                guard !store.importingHistory else { return }
                if windowSession.activeSessionId != session.id {
                    selectSession(session.id)
                }
                onSelect()
            }
        )
        .modifier(SessionDragModifier(session: session, isPad: isPad, disabled: store.importingHistory))
        .contextMenu {
            sessionMenuItems(for: session)
        } preview: {
            sessionContextPreview(for: session)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            pinSwipeAction(for: session)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            trailingSwipeActions(for: session)
        }
        .disabled(store.importingHistory)
    }

    private func searchResultRow(_ session: SessionSummary, searchHit: SessionSearchHit?) -> some View {
        let snippet = (searchHit != nil && !searchHit!.snippet.isEmpty) ? searchHit!.snippet : nil
        return Button {
            selectSession(session.id, focusingMessage: searchHit?.messageId)
            onSelect()
        } label: {
            HStack(spacing: DSSpacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title.isEmpty ? tr("untitledChat") : session.title)
                        .font(DSFont.body)
                        .foregroundStyle(Color.primaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let snippet {
                        Text(highlightedSnippet(snippet, terms: SessionSearchIndex.parseTerms(trimmedQuery)))
                            .font(DSFont.caption)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 0)
                if session.pinned {
                    Image(systemName: "pin")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                if store.isStreaming(session.id) {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.vertical, DSSpacing.sm)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(SessionDragModifier(session: session, isPad: isPad, disabled: store.importingHistory))
        .contextMenu {
            sessionMenuItems(for: session)
        } preview: {
            sessionContextPreview(for: session)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            pinSwipeAction(for: session)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            trailingSwipeActions(for: session)
        }
        .disabled(store.importingHistory)
    }

    private func resolvedPreview(for session: SessionSummary) -> String {
        if let cached = store.mergedSession(session.id)?.computeLastPreview(), !cached.isEmpty {
            return cached
        }
        return (session.lastPreview ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func sessionContextPreview(for session: SessionSummary) -> some View {
        let title = session.title.isEmpty ? tr("untitledChat") : session.title
        let bodyPreview: String = {
            if let cached = store.mergedSession(session.id) {
                let path = Branches.visibleMessages(cached)
                for msg in path.reversed() {
                    if case let .assistant(reply) = msg {
                        let text = reply.replyText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { return text }
                    }
                }
                for msg in path.reversed() {
                    if case let .user(user) = msg, !user.content.isEmpty {
                        return user.content
                    }
                }
            }
            return resolvedPreview(for: session)
        }()

        return VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Text(title)
                .font(DSFont.navTitle)
                .foregroundStyle(Color.primaryText)
                .lineLimit(2)
            if !bodyPreview.isEmpty {
                Text(bodyPreview)
                    .font(DSFont.meta)
                    .foregroundStyle(Color.secondaryText)
                    .lineLimit(6)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(DSSpacing.lg)
        .frame(width: 300, alignment: .leading)
        .background(Color.elevatedFill)
    }

    @ViewBuilder
    private func pinSwipeAction(for session: SessionSummary) -> some View {
        Button {
            store.togglePin(session.id)
        } label: {
            Label(tr(session.pinned ? "unpinSession" : "pinSession"), systemImage: session.pinned ? "pin.slash" : "pin")
        }
        .tint(Color.brand)
    }

    @ViewBuilder
    private func trailingSwipeActions(for session: SessionSummary) -> some View {
        Button(role: .destructive) {
            performWindowScopedSoftDelete(sessionId: session.id, windowSession: windowSession, container: container)
        } label: {
            Label(tr("delete"), systemImage: "trash")
        }
        Button {
            container.windows.markFocused(windowSession)
            router.renameTarget = session
        } label: {
            Label(tr("sessionItemMenuRenameOption"), systemImage: "pencil")
        }
        .tint(Color.secondaryText)
    }

    private func highlightedSnippet(_ snippet: String, terms: [String]) -> AttributedString {
        var attributed = AttributedString(snippet)
        attributed.foregroundColor = Color.secondaryText
        for term in terms where !term.isEmpty {
            var searchRange = snippet.startIndex..<snippet.endIndex
            while let found = snippet.range(of: term, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
                if let attrStart = AttributedString.Index(found.lowerBound, within: attributed),
                   let attrEnd = AttributedString.Index(found.upperBound, within: attributed) {
                    attributed[attrStart..<attrEnd].foregroundColor = Color.brandText
                    attributed[attrStart..<attrEnd].font = DSFont.caption.weight(.semibold)
                }
                searchRange = found.upperBound..<snippet.endIndex
            }
        }
        return attributed
    }

    @ViewBuilder
    private func sessionMenuItems(for session: SessionSummary) -> some View {
        Button {
            store.togglePin(session.id)
        } label: {
            Label(tr(session.pinned ? "unpinSession" : "pinSession"), systemImage: session.pinned ? "pin.slash" : "pin")
        }
        Button {
            router.renameTarget = session
        } label: {
            Label(tr("sessionItemMenuRenameOption"), systemImage: "pencil")
        }
        Button {
            prepareShare(session)
        } label: {
            Label(tr("share"), systemImage: "square.and.arrow.up")
        }
        if isPad {
            Button {
                openWindow(id: "chat-session", value: session.id)
                onSelect()
            } label: {
                Label(tr("openInNewWindow"), systemImage: "macwindow.badge.plus")
            }
        }
        Divider()
        Button(role: .destructive) {
            router.deleteTarget = session
        } label: {
            Label(tr("delete"), systemImage: "trash")
        }
    }

    private func prepareShare(_ summary: SessionSummary) {
        let title = summary.title.isEmpty ? tr("untitledChat") : summary.title
        if let md = store.exportMarkdown(for: summary.id) {
            shareItem = ShareableConversation(title: title, markdown: md)
            return
        }
        Task { @MainActor in
            if let loaded = (try? await container.repository.loadSession(summary.id)) ?? nil,
               let md = ConversationExportBuilder.markdownDocument(for: loaded, locale: settings.locale) {
                shareItem = ShareableConversation(title: title, markdown: md)
            }
        }
    }
}

private struct SidebarListChromeModifier: ViewModifier {
    var isSplitSidebar: Bool

    func body(content: Content) -> some View {
        if isSplitSidebar {
            content
                .listStyle(.sidebar)
                .listSectionSpacing(6)
                .scrollDismissesKeyboard(.interactively)
        } else {
            content
                .listStyle(.plain)
                .scrollDismissesKeyboard(.interactively)
                .scrollContentBackground(.hidden)
        }
    }
}

private struct SessionDragModifier: ViewModifier {
    var session: SessionSummary
    var isPad: Bool
    var disabled: Bool

    func body(content: Content) -> some View {
        if isPad && !disabled {
            content.onDrag {
                let activity = NSUserActivity(activityType: WindowSessionController.openSessionActivityType)
                activity.title = session.title.isEmpty ? tr("untitledChat") : session.title
                activity.userInfo = ["sessionId": session.id]
                let provider = NSItemProvider()
                provider.registerObject(activity, visibility: .all)
                return provider
            }
        } else {
            content
        }
    }
}

@MainActor
private func performWindowScopedSoftDelete(
    sessionId: String,
    windowSession: WindowSessionController,
    container: AppContainer
) {
    container.windows.markFocused(windowSession)
    let previouslySelected = (windowSession.activeSessionId == sessionId)
    if previouslySelected {
        windowSession.activeSessionId = nil
    }
    container.chatStore.softDelete(sessionId, toast: windowSession.toast) { [weak windowSession] in
        if previouslySelected {
            windowSession?.activeSessionId = sessionId
        }
    }
}

/// Rename / delete dialogs shared by both layouts.
struct SessionDialogs: ViewModifier {
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @State private var renameText = ""

    func body(content: Content) -> some View {
        @Bindable var router = windowSession.router
        content
            .alert(tr("renameSessionTitle"), isPresented: Binding(
                get: { router.renameTarget != nil },
                set: { if !$0 { router.renameTarget = nil } }
            )) {
                TextField(tr("renameSessionPlaceholder"), text: $renameText)
                Button(tr("cancel"), role: .cancel) {}
                Button(tr("save")) {
                    if let target = router.renameTarget {
                        container.chatStore.rename(target.id, title: renameText.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }
            }
            .onChange(of: router.renameTarget) { _, target in
                renameText = target?.title ?? ""
            }
            .confirmationDialog(tr("deleteSessionModalContentTitle"), isPresented: Binding(
                get: { router.deleteTarget != nil },
                set: { if !$0 { router.deleteTarget = nil } }
            ), titleVisibility: .visible, presenting: router.deleteTarget) { target in
                Button(tr("delete"), role: .destructive) {
                    performWindowScopedSoftDelete(sessionId: target.id, windowSession: windowSession, container: container)
                }
                Button(tr("cancel"), role: .cancel) {}
            } message: { _ in
                Text(tr("deleteSessionWithFilesDescription"))
            }
    }
}

#if DEBUG
#Preview("Sidebar · Split Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    NavigationSplitView {
        SidebarView(isSplitSidebar: true)
    } detail: {
        Color.chatBackground
    }
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .preferredColorScheme(.light)
}

#Preview("Sidebar · Drawer Dark") {
    let container = AppContainer.preview(locale: .zhCN, theme: .dark)
    SidebarView(isSplitSidebar: false)
        .background(Color.sidebarBackground)
        .environment(\.appContainer, container)
        .environment(\.locale, AppLocale.zhCN.foundationLocale)
        .preferredColorScheme(.dark)
}

#Preview("Sidebar · Empty EN AX3") {
    let container = AppContainer.preview(activeSessionIndex: nil, locale: .enUS, theme: .light, emptySessions: true)
    SidebarView(isSplitSidebar: false)
        .environment(\.appContainer, container)
        .environment(\.locale, AppLocale.enUS.foundationLocale)
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.light)
}
#endif
