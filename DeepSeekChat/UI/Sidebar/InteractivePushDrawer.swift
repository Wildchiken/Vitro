import SwiftUI
import UIKit

// MARK: - Horizontal Scroll Exclusion Registry

/// Plain reference-type registry tracking live global frames of horizontally scrollable views
/// (code blocks, wide tables, wide display formulas) without causing SwiftUI view invalidations.
@MainActor
final class DrawerGestureExclusionRegistry {
    private var regions: [UUID: CGRect] = [:]

    func update(_ rect: CGRect, for id: UUID) {
        if rect.isEmpty || rect.width <= 0 || rect.height <= 0 {
            regions.removeValue(forKey: id)
        } else {
            regions[id] = rect
        }
    }

    func remove(_ id: UUID) {
        regions.removeValue(forKey: id)
    }

    func contains(globalPoint: CGPoint) -> Bool {
        regions.values.contains { !$0.isEmpty && $0.contains(globalPoint) }
    }
}

private struct DrawerExclusionRegistryKey: EnvironmentKey {
    static var defaultValue: DrawerGestureExclusionRegistry {
        MainActor.assumeIsolated { DrawerGestureExclusionRegistry() }
    }
}

extension EnvironmentValues {
    var drawerExclusionRegistry: DrawerGestureExclusionRegistry {
        get { self[DrawerExclusionRegistryKey.self] }
        set { self[DrawerExclusionRegistryKey.self] = newValue }
    }
}

private struct DrawerGestureExclusionModifier: ViewModifier {
    var active: Bool
    @Environment(\.drawerExclusionRegistry) private var registry
    @State private var regionId = UUID()

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .global)
            } action: { newFrame in
                if active {
                    registry.update(newFrame, for: regionId)
                } else {
                    registry.remove(regionId)
                }
            }
            .onChange(of: active) { _, isActive in
                if !isActive {
                    registry.remove(regionId)
                }
            }
            .onDisappear {
                registry.remove(regionId)
            }
    }
}

extension View {
    /// Registers this view's global frame so `PushDrawerContainer` yields horizontal swipes to it.
    func excludesDrawerGesture(_ active: Bool = true) -> some View {
        modifier(DrawerGestureExclusionModifier(active: active))
    }
}

// MARK: - Interactive iOS Push Drawer

/// Clips horizontally to the container's leading/trailing bounds while leaving top and bottom
/// safe areas unclipped so Liquid Glass toolbar buttons, soft scroll-edge fades behind the status
/// bar, and full-height sidebar backgrounds never get sliced at the safe-area boundary.
private struct HorizontalOnlyClipShape: Shape {
    func path(in rect: CGRect) -> Path {
        let verticalOverflow: CGFloat = 2000
        return Path(CGRect(
            x: rect.minX,
            y: rect.minY - verticalOverflow,
            width: rect.width,
            height: rect.height + verticalOverflow * 2
        ))
    }
}

/// Interactive iOS push drawer: dragging right from anywhere on the chat canvas pushes the
/// main content column rightward in lockstep while revealing the sidebar beside it, yielding
/// immediately to horizontal scroll views (code blocks, tables, wide math) and active text selection.
struct PushDrawerContainer<Sidebar: View, Content: View>: View {
    @Binding var isOpen: Bool
    var disableGestures: Bool = false
    @ViewBuilder var sidebar: Sidebar
    @ViewBuilder var content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var exclusionRegistry = DrawerGestureExclusionRegistry()
    @State private var dragTranslation: CGFloat = 0
    @State private var isDragging = false
    @State private var containerWidth: CGFloat = 393

    private static var pushedCornerRadius: CGFloat { 32 }

    var body: some View {
        let width = max(1, min(316, containerWidth * 0.82))
        let base = isOpen ? width : 0
        let rawOffset = base + dragTranslation
        let clampedOffset = min(max(rawOffset, 0), width)
        let progress = clampedOffset / width
        let isDark = colorScheme == .dark

        ZStack(alignment: .leading) {
            sidebar
                .frame(width: width)
                .frame(maxHeight: .infinity)
                .background(Color.sidebarBackground.ignoresSafeArea())
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(Color.hairline)
                        .frame(width: 0.5)
                        .ignoresSafeArea()
                }
                .offset(x: clampedOffset - width)
                .allowsHitTesting(isOpen || progress > 0.01)
                .accessibilityHidden(!isOpen)
                .accessibilityAddTraits(isOpen ? .isModal : [])
                .zIndex(0)

            content
                .environment(\.drawerExclusionRegistry, exclusionRegistry)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.chatBackground.ignoresSafeArea())
                .overlay {
                    if isOpen || progress > 0.01 {
                        Color.black.opacity((isDark ? 0.36 : 0.16) * progress)
                            .ignoresSafeArea()
                            .allowsHitTesting(isOpen)
                            .accessibilityLabel(tr("closeSidebar"))
                            .accessibilityAddTraits(.isButton)
                            .onTapGesture {
                                withAnimation(reduceMotion ? nil : DSMotion.spring) {
                                    dragTranslation = 0
                                    isOpen = false
                                }
                            }
                    }
                }
                // As the drawer opens, the pushed chat page becomes a rounded card (radius follows progress,
                // so it is square when closed). The mask ignores safe areas so the status-bar area is rounded too.
                .mask {
                    RoundedRectangle(cornerRadius: Self.pushedCornerRadius * progress, style: .continuous)
                        .ignoresSafeArea()
                }
                .overlay {
                    if progress > 0.01 {
                        RoundedRectangle(cornerRadius: Self.pushedCornerRadius * progress, style: .continuous)
                            .strokeBorder(Color.hairline, lineWidth: 0.5)
                            .ignoresSafeArea()
                            .allowsHitTesting(false)
                    }
                }
                .offset(x: clampedOffset)
                .zIndex(1)
        }
        .clipShape(HorizontalOnlyClipShape())
        .background {
            DrawerPanGestureBridge(
                isOpen: isOpen,
                drawerWidth: width,
                disableGestures: disableGestures,
                exclusionRegistry: exclusionRegistry,
                onDragChanged: { translation in
                    if !isDragging {
                        isDragging = true
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                    }
                    dragTranslation = translation
                },
                onDragEnded: { translation, velocityX in
                    let projected = base + translation + velocityX * 0.22
                    let nextOpen = projected > width * (isOpen ? 0.58 : 0.36)
                    isDragging = false
                    withAnimation(reduceMotion ? nil : DSMotion.spring) {
                        dragTranslation = 0
                        isOpen = nextOpen
                    }
                }
            )
        }
        .accessibilityAction(.escape) {
            guard isOpen else { return }
            withAnimation(reduceMotion ? nil : DSMotion.spring) {
                dragTranslation = 0
                isOpen = false
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.chatBackground.ignoresSafeArea())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { newWidth in
            if newWidth > 0 { containerWidth = newWidth }
        }
        .animation(reduceMotion || isDragging ? nil : DSMotion.spring, value: isOpen)
        .animation(reduceMotion || isDragging ? nil : DSMotion.spring, value: dragTranslation)
        .onChange(of: isOpen) { _, open in
            if open {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        }
    }
}

private struct DrawerPanGestureBridge: UIViewRepresentable {
    var isOpen: Bool
    var drawerWidth: CGFloat
    var disableGestures: Bool
    var exclusionRegistry: DrawerGestureExclusionRegistry
    var onDragChanged: @MainActor (CGFloat) -> Void
    var onDragEnded: @MainActor (CGFloat, CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isOpen: isOpen,
            drawerWidth: drawerWidth,
            disableGestures: disableGestures,
            exclusionRegistry: exclusionRegistry,
            onDragChanged: onDragChanged,
            onDragEnded: onDragEnded
        )
    }

    func makeUIView(context: Context) -> BridgeHostView {
        let view = BridgeHostView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.onWindowChange = { [weak coordinator = context.coordinator, weak view] in
            guard let coordinator, let view else { return }
            coordinator.attachIfNeeded(from: view)
        }
        return view
    }

    func updateUIView(_ uiView: BridgeHostView, context: Context) {
        let coordinator = context.coordinator
        coordinator.isOpen = isOpen
        coordinator.drawerWidth = drawerWidth
        coordinator.disableGestures = disableGestures
        coordinator.exclusionRegistry = exclusionRegistry
        coordinator.onDragChanged = onDragChanged
        coordinator.onDragEnded = onDragEnded
        coordinator.attachIfNeeded(from: uiView)
    }

    static func dismantleUIView(_ uiView: BridgeHostView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeHostView: UIView {
        var onWindowChange: (() -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            onWindowChange?()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            onWindowChange?()
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isOpen: Bool
        var drawerWidth: CGFloat
        var disableGestures: Bool
        var exclusionRegistry: DrawerGestureExclusionRegistry
        var onDragChanged: @MainActor (CGFloat) -> Void
        var onDragEnded: @MainActor (CGFloat, CGFloat) -> Void

        private weak var attachedView: UIView?
        private var panRecognizer: UIPanGestureRecognizer?

        init(
            isOpen: Bool,
            drawerWidth: CGFloat,
            disableGestures: Bool,
            exclusionRegistry: DrawerGestureExclusionRegistry,
            onDragChanged: @escaping @MainActor (CGFloat) -> Void,
            onDragEnded: @escaping @MainActor (CGFloat, CGFloat) -> Void
        ) {
            self.isOpen = isOpen
            self.drawerWidth = drawerWidth
            self.disableGestures = disableGestures
            self.exclusionRegistry = exclusionRegistry
            self.onDragChanged = onDragChanged
            self.onDragEnded = onDragEnded
        }

        func attachIfNeeded(from anchor: UIView) {
            guard anchor.window != nil else { return }
            var candidate = anchor.superview
            while let current = candidate {
                if current.next is UIViewController || current.superview is UIWindow {
                    break
                }
                guard let parent = current.superview, !(parent is UIWindow) else {
                    break
                }
                candidate = parent
            }
            guard let host = candidate,
                  !(host is UIWindow),
                  host.bounds.width >= 220,
                  host !== attachedView else { return }
            detach()

            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = true
            host.addGestureRecognizer(pan)
            attachedView = host
            panRecognizer = pan
        }

        func detach() {
            if let pan = panRecognizer, let view = attachedView {
                view.removeGestureRecognizer(pan)
            }
            panRecognizer = nil
            attachedView = nil
        }

        @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
            guard let view = pan.view else { return }
            let tx = pan.translation(in: view).x
            let vx = pan.velocity(in: view).x
            switch pan.state {
            case .began, .changed:
                onDragChanged(tx)
            case .ended, .cancelled, .failed:
                onDragEnded(tx, vx)
            default:
                break
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard !disableGestures,
                  let pan = gestureRecognizer as? UIPanGestureRecognizer,
                  let view = pan.view else {
                return false
            }

            let velocity = pan.velocity(in: view)
            let translation = pan.translation(in: view)
            let dx = abs(translation.x) > 1 ? translation.x : velocity.x
            let dy = (abs(translation.x) > 1 || abs(translation.y) > 1) ? translation.y : velocity.y
            guard abs(dx) > abs(dy) * 1.1 else {
                return false
            }

            let point = pan.location(in: view)
            let windowPoint = pan.location(in: view.window)
            let startPoint = CGPoint(x: windowPoint.x - translation.x, y: windowPoint.y - translation.y)
            let hitView = view.hitTest(point, with: nil)

            if isOpen {
                guard dx < 0 else { return false }
                if point.x < drawerWidth, Self.isInsideSidebarRow(hitView) {
                    return false
                }
                return true
            } else {
                guard dx > 0 else { return false }
                if exclusionRegistry.contains(globalPoint: startPoint)
                    || exclusionRegistry.contains(globalPoint: windowPoint) {
                    return false
                }
                if Self.shouldYieldToInnerView(hitView) {
                    return false
                }
                return true
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            guard !isOpen, let scrollView = otherGestureRecognizer.view as? UIScrollView else {
                return false
            }
            let windowPoint = gestureRecognizer.location(in: gestureRecognizer.view?.window)
            if exclusionRegistry.contains(globalPoint: windowPoint) {
                return false
            }
            let isHorizontallyScrollable = scrollView.isScrollEnabled
                && scrollView.contentSize.width > scrollView.bounds.width + 2
            return !isHorizontallyScrollable
        }

        private static func shouldYieldToInnerView(_ hitView: UIView?) -> Bool {
            var cursor = hitView
            while let current = cursor {
                if let scrollView = current as? UIScrollView,
                   scrollView.isScrollEnabled,
                   scrollView.contentSize.width > scrollView.bounds.width + 2 {
                    return true
                }
                if let textView = current as? UITextView,
                   textView.isEditable || textView.isFirstResponder || textView.selectedRange.length > 0 {
                    return true
                }
                if current is UISlider || current is UISwitch {
                    return true
                }
                cursor = current.superview
            }
            return false
        }

        private static func isInsideSidebarRow(_ hitView: UIView?) -> Bool {
            var cursor = hitView
            while let current = cursor {
                if current is UICollectionViewCell || current is UITableViewCell {
                    return true
                }
                cursor = current.superview
            }
            return false
        }
    }
}
