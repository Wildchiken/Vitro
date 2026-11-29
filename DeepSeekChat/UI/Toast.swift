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

    private func present(_ toast: Toast) {
        current = toast
        AccessibilityNotification.Announcement(toast.text).post()
        dismissTask?.cancel()
        let id = toast.id
        // Toasts with a button (Undo, a link) stay long enough to reach for; VoiceOver users get twice the time.
        let base: Double = (toast.link == nil && toast.action == nil) ? 3.5 : 8
        let delay: Duration = .seconds(UIAccessibility.isVoiceOverRunning ? base * 2 : base)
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
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var errorTrigger = 0
    @State private var successTrigger = 0

    var body: some View {
        let center = windowSession.toast
        let router = windowSession.router
        let dockAtBottom = isSheetContext || horizontalSizeClass == .regular

        GeometryReader { proxy in
            let overlayTopY = proxy.frame(in: .global).minY
            let navBarClearance = max(0, router.topChromeBottomY - overlayTopY)
            let bottomOffset: CGFloat = if isSheetContext {
                DSSpacing.lg
            } else if router.bottomDockHeight > 0 {
                router.bottomDockHeight + DSSpacing.sm
            } else {
                DSSpacing.xl
            }

            VStack(spacing: 0) {
                if dockAtBottom {
                    Spacer(minLength: 0)
                    toastView(center: center, dockAtBottom: true)
                        .padding(.bottom, bottomOffset)
                } else {
                    toastView(center: center, dockAtBottom: false)
                        .padding(.top, navBarClearance + DSSpacing.xs)
                    Spacer(minLength: 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
    private func toastView(center: ToastCenter, dockAtBottom: Bool) -> some View {
        if let toast = center.current {
            let shape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
            let edge: Edge = dockAtBottom ? .bottom : .top
            let transition: AnyTransition = reduceMotion
                ? .opacity
                : .move(edge: edge).combined(with: .opacity)

            HStack(spacing: DSSpacing.xs) {
                switch toast.style {
                case .error:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(DSFont.rowTitle.weight(.medium))
                        .foregroundStyle(Color.errorText)
                case .success:
                    Image(systemName: "checkmark.circle.fill")
                        .font(DSFont.rowTitle.weight(.medium))
                        .foregroundStyle(Color.successText)
                case .info:
                    EmptyView()
                }
                Text(toast.text)
                    .font(DSFont.rowTitle)
                    .foregroundStyle(Color.primaryText)
                    .multilineTextAlignment(.leading)
                if let link = toast.link, let title = toast.linkTitle {
                    Button(title) { openURL(link) }
                        .font(DSFont.rowTitle.weight(.semibold))
                        .foregroundStyle(Color.brandText)
                }
                if let action = toast.action {
                    Button(action.title) {
                        action.handler()
                        center.dismiss()
                    }
                    .font(DSFont.rowTitle.weight(.semibold))
                    .foregroundStyle(Color.brandText)
                }
            }
            .padding(.leading, toast.style == .error ? DSSpacing.lg + 2 : DSSpacing.lg)
            .padding(.trailing, DSSpacing.lg)
            .padding(.vertical, DSSpacing.sm)
            .overlay(alignment: .leading) {
                if toast.style == .error {
                    Capsule()
                        .fill(Color.errorText)
                        .frame(width: 3)
                        .padding(.leading, 6)
                        .padding(.vertical, 8)
                }
            }
            .floatingGlass(in: shape)
            .padding(.horizontal, DSSpacing.xl)
            .contentShape(shape)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("toast.banner")
            .transition(transition)
            .onTapGesture { center.dismiss() }
            .gesture(
                DragGesture(minimumDistance: 10)
                    .onEnded { value in
                        let dismissed = dockAtBottom
                            ? value.translation.height > 12
                            : value.translation.height < -12
                        if dismissed { center.dismiss() }
                    }
            )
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
