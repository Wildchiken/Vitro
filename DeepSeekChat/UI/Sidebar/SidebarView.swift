import SwiftUI
import UIKit

/// Conversation list: the sidebar column of the system `NavigationSplitView`. On iPhone the split view collapses
/// into a stack and this list is its root page.
struct SidebarView: View {
    private struct ShareableConversation: Identifiable {
        let id = UUID()
        let title: String
        let markdown: String
    }

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.openWindow) private var openWindow
    /// True when the split view is collapsed into a stack (iPhone): this list is the root page. Passed in by
    /// RootView, because inside the sidebar column the size class reads compact even on iPad.
    var isStackRoot = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var shareItem: ShareableConversation?
    var onSelect: () -> Void = {}

    private var store: ChatStore { container.chatStore }
    private var router: AppRouter { windowSession.router }
    private var settings: AppSettings { container.settings }
    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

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
        list
            .navigationTitle(tr("sidebarChats"))
            .navigationBarTitleDisplayMode(.large)
            // Always shown: with automatic display the field is missing at accessibility text sizes.
            .searchable(
                text: $query,
                isPresented: $isSearchPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: tr("searchSessions")
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            // Both bottom bars are put away while searching: the keyboard is translucent, and New chat glowed
            // through it.
            .toolbar { sidebarToolbar }
            .toolbarVisibility(isSearchPresented ? .hidden : .automatic, for: .bottomBar)
            .modifier(BottomBar(isShown: isStackRoot && !isSearchPresented) { stackRootBar })
            .task(id: "\(settings.activeProfileId)|\(settings.hasAPIKey)|\(settings.apiBaseURL)") {
                await refreshBalanceIfNeeded()
            }
        .task {
            if let initial = router.initialSidebarSearchQuery {
                router.initialSidebarSearchQuery = nil
                query = initial
                // Show the field as active, as after typing, so the query stays visible and editable.
                isSearchPresented = true
                store.updateSearchQuery(initial, debounce: .zero)
            }
        }
        .onChange(of: query) { _, newValue in
            store.updateSearchQuery(newValue)
        }
        .onChange(of: router.sidebarSearchFocusRequest) { _, _ in
            Task { @MainActor in
                await Task.yield()
                isSearchPresented = true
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

    /// iPad sidebar: Settings in the bottom toolbar (New chat lives in the chat's top bar, which stays visible
    /// with or without the sidebar).
    @ToolbarContentBuilder
    private var sidebarToolbar: some ToolbarContent {
        if !isStackRoot {
            ToolbarItemGroup(placement: .bottomBar) {
                settingsButton()
                Spacer()
            }
        }
    }

    /// iPhone: Settings on the leading side, New chat on the trailing side as the screen's one filled button.
    /// Drawn as part of the page, not as a toolbar: a toolbar stayed on top of the chat while the chat slid in,
    /// covering its composer.
    private var stackRootBar: some View {
        HStack {
            stackRootSettingsButton

            Spacer()

            Button(action: startNewChat) {
                HStack(spacing: DSSpacing.xs) {
                    Image(systemName: "square.and.pencil")
                        .font(.title3.weight(.medium))
                    Text(tr("newChatTitle"))
                        .font(DSFont.body.weight(.semibold))
                }
                .frame(height: Self.barLabelHeight)
                .padding(.horizontal, DSSpacing.xxs)
            }
            .glassButtonStyle(prominent: true)
            .tint(Color.brand)
            .disabled(store.importingHistory)
            .accessibilityLabel(tr("newChat"))
            .accessibilityIdentifier("sidebar.newChatButton")
        }
        // The sizes and place of the system bar it stands in for.
        .controlSize(.regular)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, DSSpacing.xl + DSSpacing.xxs)
        .padding(.bottom, -DSSpacing.xs)
    }

    /// A glass circle on iOS 26, a bare symbol before it, as toolbar buttons are drawn.
    @ViewBuilder
    private var stackRootSettingsButton: some View {
        let button = settingsButton(labelSize: Self.barLabelHeight)
            .font(.title2)
            .tint(Color.primaryText)
        if #available(iOS 26, *) {
            button.buttonStyle(.glass).buttonBorderShape(.circle)
        } else {
            button.buttonStyle(.borderless)
        }
    }

    /// With the glass around it, a label this high makes a button as tall as the system bar's (48 pt).
    private static let barLabelHeight: CGFloat = 32

    private func settingsButton(labelSize: CGFloat? = nil) -> some View {
        Button {
            router.openSettings(settings.hasAPIKey ? .root : .accountAndAPI)
        } label: {
            Image(systemName: "gearshape")
                .frame(width: labelSize, height: labelSize)
        }
        .accessibilityLabel(tr("settings"))
        .accessibilityValue(footerDetail ?? "")
        .accessibilityIdentifier("sidebar.settingsButton")
    }

    private func startNewChat() {
        container.windows.markFocused(windowSession)
        container.readAloud.stop()
        windowSession.activeSessionId = nil
        store.setLastActiveFallback(nil)
        onSelect()
        windowSession.router.focusComposer()
    }

    private var footerDetail: String? {
        guard settings.hasAPIKey else { return tr("addAPIKey") }
        return settings.accountBalance?.formattedDisplay.map { tr("accountBalanceFormat", ["amount": $0]) }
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
            ContentUnavailableView {
                Label(tr("noSessionsYet"), systemImage: "bubble.left.and.bubble.right")
            } description: {
                Text(tr("noSessionsHint"))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSearchActive && filtered.isEmpty && !store.isSearching {
            ContentUnavailableView.search(text: query)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isSearchActive {
            List {
                Section {
                    ForEach(filtered) { session in
                        searchResultRow(session, searchHit: store.searchHits[session.id])
                    }
                } header: {
                    HStack(spacing: DSSpacing.xs) {
                        Text(tr("searchResultsHeader", ["count": String(filtered.count)]))
                        if store.isSearching {
                            ProgressView().controlSize(.mini)
                        }
                    }
                    .modifier(SessionHeaderStyle(flat: isStackRoot))
                }
            }
            .modifier(SessionListStyle(flat: isStackRoot))
        } else {
            let groups = SessionGroups.group(filtered)
            // iPad keeps the current chat selected in the sidebar. On iPhone the list is the root of a stack:
            // no selection (going back clears it, and a kept selection would push the chat again); a tap opens it.
            if !isStackRoot {
                List(selection: sessionSelection) {
                    groupedSections(groups)
                }
                .listStyle(.sidebar)
            } else {
                List {
                    groupedSections(groups)
                }
                .modifier(SessionListStyle(flat: true))
            }
        }
    }

    private func groupedSections(_ groups: [SessionGroups.Group]) -> some View {
        ForEach(groups) { group in
            Section {
                sessionRows(group.sessions)
            } header: {
                Text(group.label)
                    .modifier(SessionHeaderStyle(flat: isStackRoot))
            }
        }
    }

    private func sessionRows(_ sessions: [SessionSummary]) -> some View {
        ForEach(sessions) { session in
            sessionRow(session)
                .tag(session.id)
        }
    }

    /// Large text fills the row, so it needs more air to stay apart from its neighbours.
    private var flatRowInsets: EdgeInsets {
        let vertical: CGFloat = dynamicTypeSize.isAccessibilitySize ? 12 : 4
        return EdgeInsets(top: vertical, leading: 16, bottom: vertical, trailing: 16)
    }

    /// One line per chat: the title (plus a spinner while it is generating). Snippets appear only in search results.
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
        .listRowInsets(isStackRoot ? flatRowInsets : nil)
        .listRowSeparator(isStackRoot ? .hidden : .automatic)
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
        .listRowInsets(isStackRoot ? EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16) : nil)
        .listRowSeparator(.hidden)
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
        .tint(.red) // the app-wide brand tint would otherwise paint delete blue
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

#if DEBUG
#Preview("Sidebar · Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    NavigationSplitView {
        SidebarView()
    } detail: {
        Color.chatBackground
    }
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .preferredColorScheme(.light)
}

#Preview("Sidebar · Dark") {
    let container = AppContainer.preview(locale: .zhCN, theme: .dark)
    NavigationStack { SidebarView() }
        .environment(\.appContainer, container)
        .environment(\.locale, AppLocale.zhCN.foundationLocale)
        .preferredColorScheme(.dark)
}
#endif

/// A bar of the page's own along its bottom edge. On iOS 26 the content fades under it as under a system bar.
private struct BottomBar<Bar: View>: ViewModifier {
    var isShown: Bool
    @ViewBuilder var bar: Bar

    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.safeAreaBar(edge: .bottom) {
                if isShown { bar }
            }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if isShown {
                    bar.padding(.vertical, DSSpacing.sm).background(.bar)
                }
            }
        }
    }
}

/// Flat, separator-free list on iPhone (the root page); the system sidebar look elsewhere.
private struct SessionListStyle: ViewModifier {
    var flat: Bool

    func body(content: Content) -> some View {
        if flat {
            content
                .listStyle(.plain)
                .listSectionSpacing(0)
                // One-line rows: the 52 pt system default left date labels floating halfway between groups.
                .environment(\.defaultMinListRowHeight, 44)
        } else {
            content.listStyle(.sidebar)
        }
    }
}

/// Date group labels: small and secondary on the flat list, the system header in the sidebar.
private struct SessionHeaderStyle: ViewModifier {
    var flat: Bool

    func body(content: Content) -> some View {
        if flat {
            content
                .font(DSFont.rowTitle)
                .foregroundStyle(Color.secondaryText)
                .textCase(nil)
                .listRowInsets(EdgeInsets(top: 18, leading: 16, bottom: 0, trailing: 16))
        } else {
            content
        }
    }
}
