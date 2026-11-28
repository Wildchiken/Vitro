import SwiftUI
import UIKit

struct SidebarListChromeModifier: ViewModifier {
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

struct SessionDragModifier: ViewModifier {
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
func performWindowScopedSoftDelete(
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
