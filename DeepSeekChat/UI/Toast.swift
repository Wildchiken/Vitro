import SwiftUI
import Observation

/// Transient per-window notifications (port of the web `Toast`).
@MainActor
@Observable
final class ToastCenter: ToastPresenting {

    typealias Style = AppNoticeStyle

    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var style: Style
        var link: URL?
        var linkTitle: String?
        var action: ToastAction?

        static func == (lhs: Toast, rhs: Toast) -> Bool {
            lhs.id == rhs.id
                && lhs.text == rhs.text
                && lhs.style == rhs.style
                && lhs.link == rhs.link
                && lhs.linkTitle == rhs.linkTitle
        }
    }

    private(set) var current: Toast?
    @ObservationIgnored private var queued: Toast?
    @ObservationIgnored private var dismissTask: Task<Void, Never>?

    init() {}

    func show(
        _ text: String,
        style: Style = .info,
        link: URL? = nil,
        linkTitle: String? = nil,
        action: ToastAction? = nil
    ) {
        guard !text.isEmpty else { return }
        let next = Toast(text: text, style: style, link: link, linkTitle: linkTitle, action: action)
        if current?.style == .error && style != .error {
            queued = next
            return
        }
        if style == .error {
            queued = nil
        }
        present(next)
    }

    func show(_ message: LocalMessage, style: Style = .info) {
        show(message.text, style: style)
    }

    func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        if let next = queued {
            queued = nil
            withAnimation(DSMotion.quickSpring) { present(next) }
        } else {
            withAnimation(DSMotion.quickSpring) { current = nil }
        }
    }

    /// Toasts with a button (Undo, a link) stay long enough to reach for; VoiceOver users get twice the time.
    var actionLifetime: Duration { .seconds(UIAccessibility.isVoiceOverRunning ? 16 : 8) }

    func retract(actionID: UUID) {
        if queued?.action?.id == actionID { queued = nil }
        if current?.action?.id == actionID { dismiss() }
    }

    private func present(_ toast: Toast) {
        current = toast
        AccessibilityNotification.Announcement(toast.text).post()
        dismissTask?.cancel()
        let id = toast.id
        let delay: Duration = (toast.link == nil && toast.action == nil)
            ? .seconds(UIAccessibility.isVoiceOverRunning ? 7 : 3.5) : actionLifetime
        dismissTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, self?.current?.id == id else { return }
            self?.dismiss()
        }
    }
}

struct ToastOverlay: View {
    var isSheetContext = false

    @Environment(\.windowSession) private var windowSession
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var errorTrigger = 0
    @State private var successTrigger = 0

    var body: some View {
        let center = windowSession.toast

        // Over a chat or the list a notice comes down onto the title bar, so it never sits on the text being
        // read. Sheets keep it at the bottom, clear of their own title bar.
        VStack(spacing: 0) {
            if isSheetContext {
                Spacer(minLength: 0)
                toastView(center: center)
                    .padding(.bottom, DSSpacing.lg)
            } else {
                toastView(center: center)
                    .padding(.top, DSSpacing.xxs)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: center.current)
        .onChange(of: center.current?.id) { _, _ in
            guard let style = center.current?.style else { return }
            switch style {
            case .error: errorTrigger += 1
            case .success: successTrigger += 1
            case .info: break
            }
        }
        .sensoryFeedback(.error, trigger: errorTrigger)
        .sensoryFeedback(.success, trigger: successTrigger)
    }

    @ViewBuilder
    private func toastView(center: ToastCenter) -> some View {
        if let toast = center.current {
            let edge: Edge = isSheetContext ? .bottom : .top
            let transition: AnyTransition = reduceMotion
                ? .opacity
                : .move(edge: edge).combined(with: .opacity)
            // A short confirmation stays small; anything to read or act on takes the width.
            let isConfirmation = toast.style != .error && toast.link == nil && toast.action == nil
            let icon: NoticeIcon? = switch toast.style {
            case .error: .error
            case .success: .success
            case .info: nil
            }

            NoticeCard(
                icon: icon,
                text: toast.text,
                stretches: !isConfirmation,
                // Solid, so nothing underneath shows through; sheets have a grey background of their own.
                fill: isSheetContext ? Color(.secondarySystemGroupedBackground) : Color.elevatedFill,
                staysShort: true
            ) {
                if let link = toast.link, let title = toast.linkTitle {
                    Button(title) { openURL(link) }
                }
                if let action = toast.action {
                    Button(action.title) {
                        action.handler()
                        center.dismiss()
                    }
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
            .onTapGesture { center.dismiss() }
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onEnded { value in
                        let dismissed = isSheetContext
                            ? value.translation.height > 12
                            : value.translation.height < -12
                        if dismissed { center.dismiss() }
                    }
            )
            .shadow(color: .black.opacity(0.16), radius: 16, y: 6)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toast.banner")
            .frame(maxWidth: 480)
            .padding(.horizontal, DSSpacing.md)
            .transition(transition)
            .id(toast.id)
        }
    }
}

#if DEBUG
#Preview("Toast · Error Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    let windowSession = WindowSessionController()
    let _ = windowSession.toast.show(
        tr("commonNetworkErrorToast"),
        style: .error,
        action: ToastAction(title: tr("retry")) {}
    )
    Color.chatBackground
        .ignoresSafeArea()
        .overlay { ToastOverlay() }
        .environment(\.appContainer, container)
        .environment(\.windowSession, windowSession)
        .environment(\.locale, AppLocale.zhCN.foundationLocale)
        .preferredColorScheme(.light)
}

#Preview("Toast · Error Dark EN AX3") {
    let container = AppContainer.preview(locale: .enUS, theme: .dark)
    let windowSession = WindowSessionController()
    let _ = windowSession.toast.show(
        tr("sessionDeleted"),
        style: .error,
        action: ToastAction(title: tr("undo")) {}
    )
    Color.chatBackground
        .ignoresSafeArea()
        .overlay { ToastOverlay() }
        .environment(\.appContainer, container)
        .environment(\.windowSession, windowSession)
        .environment(\.locale, AppLocale.enUS.foundationLocale)
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.dark)
}
#endif
