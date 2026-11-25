import SwiftUI
import UIKit

/// Native session history sidebar (`NavigationSplitView` column on regular width,
/// Notes-density compact drawer inside `PushDrawerContainer` on compact width).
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
        Group {
            if isSplitSidebar {
                sidebarContent
            } else {
                NavigationStack {
                    sidebarContent
                        .background(Color.sidebarBackground.ignoresSafeArea())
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

    private var sidebarContent: some View {
        VStack(spacing: 0) {
            list
            accountFooter
        }
            .navigationTitle(tr("appTitle"))
            .navigationBarTitleDisplayMode(isSplitSidebar ? .large : .inline)
            .searchable(
                text: $query,
                isPresented: $isSearchPresented,
                placement: isSplitSidebar ? .sidebar : .navigationBarDrawer(displayMode: .always),
                prompt: tr("searchSessions")
            )
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    newChatToolbarButton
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
                    isSearchPresented = true
                }
            }
    }

    private var newChatToolbarButton: some View {
        Button {
            container.windows.markFocused(windowSession)
            container.readAloud.stop()
            windowSession.activeSessionId = nil
            store.setLastActiveFallback(nil)
            onSelect()
        } label: {
            Image(systemName: "square.and.pencil")
                .foregroundStyle(store.importingHistory ? Color.tertiaryText : Color.primaryText)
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
                        .fill(Color.brand.opacity(0.14))
                        .frame(width: 34, height: 34)
                        .overlay {
                            Image(systemName: "person.crop.circle")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(Color.brandText)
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
                        .font(DSFont.rowTitle.weight(.medium))
                        .foregroundStyle(Color.primaryText)
                        .lineLimit(1)
                    Text(balanceSubtitle)
                        .font(DSFont.caption)
                        .foregroundStyle(settings.hasAPIKey ? Color.secondaryText : Color.errorText)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "gearshape")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Color.secondaryText)
            }
            .padding(.horizontal, DSSpacing.lg)
            .padding(.vertical, DSSpacing.sm + 2)
            .frame(minHeight: 54)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .background {
            if !isSplitSidebar {
                Color.sidebarBackground
                    .ignoresSafeArea(edges: .bottom)
            }
        }
        .overlay(alignment: .top) {
            Divider().overlay(Color.hairline.opacity(isSplitSidebar ? 0.5 : 0.7))
        }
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
                    .font(DSFont.caption.weight(.medium))
                    .foregroundStyle(Color.secondaryText)
                    .textCase(nil)
                }
            }
            .modifier(SidebarListChromeModifier(isSplitSidebar: isSplitSidebar))
        } else {
            List(selection: sessionSelection) {
                ForEach(SessionGroups.group(filtered)) { group in
                    Section {
                        ForEach(group.sessions) { session in
                            compactRowStyled(
                                sessionRow(session),
                                isSelected: windowSession.activeSessionId == session.id
                            )
                            .tag(session.id)
                        }
                    } header: {
                        Text(group.label)
                            .font(DSFont.caption.weight(.medium))
                            .foregroundStyle(Color.secondaryText)
                            .textCase(nil)
                    }
                }
            }
            .modifier(SidebarListChromeModifier(isSplitSidebar: isSplitSidebar))
        }
    }

    @ViewBuilder
    private func compactRowStyled<Row: View>(_ row: Row, isSelected: Bool) -> some View {
        if isSplitSidebar {
            row
        } else {
            row
                .listRowInsets(EdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14))
                .listRowSeparatorTint(Color.hairline.opacity(0.65))
                .listRowBackground(
                    RoundedRectangle(cornerRadius: DSRadius.sm, style: .continuous)
                        .fill(isSelected ? Color.sidebarActive : Color.clear)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                )
        }
    }

    private func sessionRow(_ session: SessionSummary) -> some View {
        let previewText = resolvedPreview(for: session)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: DSSpacing.xs) {
                Text(session.title.isEmpty ? tr("untitledChat") : session.title)
                    .font(DSFont.rowTitle.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
                if store.isStreaming(session.id) {
                    ProgressView().controlSize(.mini)
                }
            }
            if !previewText.isEmpty {
                Text(previewText)
                    .font(DSFont.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.vertical, isSplitSidebar ? 2 : 1)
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
                        .font(DSFont.rowTitle.weight(.medium))
                        .foregroundStyle(.primary)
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
                    Image(systemName: "pin.fill")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                if store.isStreaming(session.id) {
                    ProgressView().controlSize(.mini)
                }
            }
        }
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
                .listSectionSpacing(4)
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
