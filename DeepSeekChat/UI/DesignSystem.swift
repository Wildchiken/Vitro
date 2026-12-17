import Observation
import SwiftUI
import UIKit

// MARK: - Design tokens (system semantic colors)

extension Color {
    /// Dynamic color from light/dark hex values with optional high-contrast and per-mode alpha.
    init(
        light: UInt32,
        dark: UInt32,
        lightHighContrast: UInt32? = nil,
        darkHighContrast: UInt32? = nil,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) {
        self.init(uiColor: UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let isHigh = traits.accessibilityContrast == .high
            let baseHex = isDark ? (isHigh ? (darkHighContrast ?? dark) : dark) : (isHigh ? (lightHighContrast ?? light) : light)
            let alpha = isDark ? darkAlpha : lightAlpha
            return UIColor(
                red: CGFloat((baseHex >> 16) & 0xFF) / 255,
                green: CGFloat((baseHex >> 8) & 0xFF) / 255,
                blue: CGFloat(baseHex & 0xFF) / 255,
                alpha: alpha
            )
        })
    }

    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }

    // System semantic colors so the app follows iOS light/dark, increased contrast, and tint settings.
    private static func system(_ color: UIColor) -> Color { Color(uiColor: color) }

    /// Brand blue (`AccentColor` asset), reserved for the main action, "on" states and links. Referenced by name
    /// because the window tint is the neutral ink color (see `RootView`).
    static let brand = Color("AccentColor")
    /// Tinted foreground for links and active labels.
    static let brandText = Color("AccentColor")
    static let userBubble = system(.secondarySystemBackground)
    static let chatBackground = system(.systemBackground)
    static let elevatedFill = system(.secondarySystemBackground)
    static let settingsBackground = system(.systemGroupedBackground)
    static let primaryText = system(.label)
    static let secondaryText = system(.secondaryLabel)
    static let tertiaryText = system(.tertiaryLabel)
    static let subtleFill = system(.tertiarySystemFill)
    static let inlineCodeFill = system(.quaternarySystemFill)
    static let codeBlockBackground = system(.secondarySystemBackground)
    static let hairline = system(.separator)
    static let toggleOnFill = Color("AccentColor").opacity(0.12)
    static let errorText = system(.systemRed)
    static let errorFill = system(.systemRed).opacity(0.12)
    static let successText = system(.systemGreen)
}

/// Dynamic Type semantic font scale anchored on `Font.TextStyle`.
enum DSFont {
    static let title = Font.title3.weight(.semibold)
    static let navTitle = Font.headline
    static let body = Font.body
    static let rowTitle = Font.subheadline
    static let meta = Font.footnote
    static let caption = Font.caption
    static let mono = Font.system(.footnote, design: .monospaced)
}

/// Corner radii (design spec): 6 inline code, 12 blocks and rows, 20 user bubble, 26 composer card.
/// Chips and buttons are capsules or circles.
enum DSRadius {
    static let inline: CGFloat = 6
    static let small: CGFloat = 12
    static let bubble: CGFloat = 20
    static let composer: CGFloat = 26
}

/// Unified vertical and horizontal rhythm spacing tokens.
enum DSSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 6
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let xxl: CGFloat = 32
}

/// Shared layout geometry tokens.
enum DSLayout {
    static let readableWidth: CGFloat = 720
}

/// Shared restrained Apple-spring animation & streaming reveal timing curve tokens.
enum DSMotion {
    static let spring = Animation.spring(response: 0.34, dampingFraction: 0.84)
    static let quickSpring = Animation.spring(response: 0.28, dampingFraction: 0.88)
    /// Counters and selection indicators: quick, with almost no overshoot.
    static let indicatorSpring = Animation.spring(response: 0.28, dampingFraction: 0.92)
    /// Short stagger between items that appear together, such as the reply's action buttons.
    static let stagger: Double = 0.035
}

/// A text swap: the old text blurs out quickly, the new one comes into focus a little slower.
/// Give the swapped view an `.id` of its content so each change is a removal plus an insertion.
struct BlurSwapTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .blur(radius: phase.isIdentity ? 0 : 5)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

/// Shows an item of a group a little after the one before it (`index` × `DSMotion.stagger`), rising into
/// focus with a light spring. Hiding is immediate. Changes only when `shown` changes, not on appear.
private struct StaggerIn: ViewModifier {
    var index: Int
    var shown: Bool
    /// Extra wait before the first item.
    var after: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let moving = !shown && !reduceMotion
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(moving ? 0.94 : 1)
            .offset(y: moving ? 4 : 0)
            .blur(radius: moving ? 2 : 0)
            .animation(
                shown
                    ? (reduceMotion ? .easeOut(duration: 0.15) : DSMotion.quickSpring.delay(after + Double(index) * DSMotion.stagger))
                    : .easeOut(duration: 0.1),
                value: shown
            )
    }
}

extension View {
    func staggerIn(_ index: Int, shown: Bool, after: Double = 0) -> some View {
        modifier(StaggerIn(index: index, shown: shown, after: after))
    }
}

extension AnyTransition {
    static var blurSwap: AnyTransition {
        .asymmetric(
            insertion: AnyTransition(BlurSwapTransition()).animation(.easeOut(duration: 0.2)),
            removal: AnyTransition(BlurSwapTransition()).animation(.easeIn(duration: 0.07))
        )
    }
}

// MARK: - Spatial Layer Surfaces (Apple iOS 26 Liquid Glass vs Elevated Content)

private struct FloatingGlassModifier<S: Shape>: ViewModifier {
    var shape: S
    var interactive: Bool
    var tint: Color?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color.elevatedFill, in: shape)
                .overlay(shape.stroke(Color.hairline, lineWidth: contrast == .increased ? 1.5 : 0.75))
        } else if #available(iOS 26, *) {
            content.glassEffect(makeGlass(), in: shape)
        } else {
            content
                .background {
                    ZStack {
                        shape.fill(.regularMaterial)
                        if let tint { shape.fill(tint.opacity(0.14)) }
                    }
                }
                .overlay(shape.stroke(Color.primary.opacity(contrast == .increased ? 0.22 : 0.08), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
        }
    }

    @available(iOS 26, *)
    private func makeGlass() -> Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        if interactive { glass = glass.interactive() }
        return glass
    }
}

private struct ElevatedSurfaceModifier<S: Shape>: ViewModifier {
    var shape: S
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background(Color.elevatedFill, in: shape)
            .overlay(shape.stroke(Color.hairline, lineWidth: colorScheme == .dark ? 0.75 : 0.67))
            .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.035), radius: 10, y: 3)
            .shadow(color: colorScheme == .dark ? .clear : .black.opacity(0.015), radius: 2, y: 1)
    }
}

extension View {
    /// Functional floating Liquid Glass on iOS 26+, frosted material fallback on iOS 18-25,
    /// and solid high-contrast fallback when Reduce Transparency is enabled.
    func floatingGlass<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(FloatingGlassModifier(shape: shape, interactive: interactive, tint: tint))
    }

    func floatingGlass(interactive: Bool = false, tint: Color? = nil) -> some View {
        floatingGlass(in: Capsule(), interactive: interactive, tint: tint)
    }

    /// Clean elevated card surface with crisp border in Dark Mode and subtle lift in Light Mode.
    func elevatedSurface<S: Shape>(in shape: S) -> some View {
        modifier(ElevatedSurfaceModifier(shape: shape))
    }

    /// Native progressive scroll edge dissolution behind top toolbar and bottom composer on iOS 26+.
    @ViewBuilder
    func softScrollEdges(_ edges: Edge.Set = .vertical) -> some View {
        if #available(iOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            self
        }
    }

    /// No system fade or blur along the top edge (iOS 26+), for content that is clipped below the title bar.
    @ViewBuilder
    func hideTopScrollEdgeEffect() -> some View {
        if #available(iOS 26, *) {
            self.scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }

    /// Pins `bar` along the bottom edge. Content scrolling under it fades into the page, and nothing shows
    /// below it: the system's soft edge alone left text readable under the composer.
    @ViewBuilder
    func fadingBottomBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        // The fade starts at the bar's own top: reaching higher, it dimmed the reply's buttons resting there.
        let backed = bar().background {
            LinearGradient(
                stops: [
                    .init(color: Color.chatBackground.opacity(0), location: 0),
                    .init(color: Color.chatBackground.opacity(0.9), location: 0.3),
                    .init(color: Color.chatBackground, location: 0.45),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(.container, edges: .bottom)
            .allowsHitTesting(false)
        }
        if #available(iOS 26, *) {
            self.safeAreaBar(edge: .bottom, spacing: 0) { backed }
        } else {
            self.safeAreaInset(edge: .bottom, spacing: 0) { backed }
        }
    }

    /// Pins `bar` (a primary button, say) along the bottom edge of a scrolling page. It rides above the keyboard,
    /// and on iOS 26 the content fades under it as under a system bar; before that the bar sits on a material.
    @ViewBuilder
    func bottomActionBar<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26, *) {
            self.safeAreaBar(edge: .bottom) { bar() }
        } else {
            self.safeAreaInset(edge: .bottom, spacing: 0) {
                bar().padding(.vertical, DSSpacing.sm).background(.bar)
            }
        }
    }

    /// Glass button style for compact floating controls.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if prominent { self.buttonStyle(.glassProminent) } else { self.buttonStyle(.glass) }
        } else {
            if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
        }
    }
}

/// Clips what goes above the top edge and nothing else, so content scrolled up never runs behind the title,
/// while content running under the bottom bar stays (it fades there).
struct TopEdgeClip: Shape {
    func path(in rect: CGRect) -> Path {
        Path(CGRect(x: rect.minX - 500, y: rect.minY, width: rect.width + 1_000, height: rect.height + 2_000))
    }
}

/// Tactile micro-spring press style honoring Accessibility Reduce Motion.
struct TactileScaleButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.965
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(!reduceMotion && configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
            .animation(
                reduceMotion ? nil : .spring(response: 0.24, dampingFraction: 0.74),
                value: configuration.isPressed
            )
    }
}

// MARK: - Small shared views

/// Active status labels ("正在思考" / "正在搜索") in the streaming text's pastel palette, drifting slowly
/// across the letters: the same "not yet final" look as words still arriving. Reduce Motion keeps them plain.
struct PastelDrift: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var phase: CGFloat = 0

    /// One pass of the palette, in points; it moves by one period per `PastelDrift.period` seconds.
    static let period: CGFloat = 150
    static let seconds: Double = 3.2

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            let palette = StreamRevealRenderer.palette(isDark: colorScheme == .dark)
            content
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        // Enough whole periods to cover the label at any offset, so the loop has no seam.
                        let periods = Int((proxy.size.width / Self.period).rounded(.up)) + 1
                        let colors = Array(repeating: palette, count: periods).flatMap { $0 } + [palette[0]]
                        LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
                            .frame(width: CGFloat(periods) * Self.period)
                            .offset(x: -phase * Self.period)
                            .blendMode(.sourceAtop)
                    }
                    .allowsHitTesting(false)
                }
                .compositingGroup()
                .onAppear(perform: start)
        } else {
            content
        }
    }

    private func start() {
        phase = 0
        withAnimation(.linear(duration: Self.seconds).repeatForever(autoreverses: false)) { phase = 1 }
    }
}

extension View {
    func pastelDrift(_ active: Bool) -> some View { modifier(PastelDrift(active: active)) }
}

/// Lightweight in-memory favicon cache resolving explicit `siteIcon` or `/favicon.ico`.
@MainActor
@Observable
final class FaviconCache {
    static let shared = FaviconCache()

    private var images: [URL: UIImage] = [:]
    private var order: [URL] = []
    private var inFlight: Set<URL> = []
    private var failed: Set<URL> = []
    @ObservationIgnored private let session: URLSession

    private init() {
        self.session = URLSession(configuration: FaviconPolicy.makeSessionConfiguration())
    }

    static func faviconURL(for source: Source) -> URL? {
        FaviconPolicy.resolve(for: source)?.url
    }

    func image(for source: Source) -> UIImage? {
        guard let url = Self.faviconURL(for: source) else { return nil }
        return images[url]
    }

    func load(for source: Source) async {
        guard let resolved = FaviconPolicy.resolve(for: source) else { return }
        let url = resolved.url
        guard images[url] == nil, !inFlight.contains(url), !failed.contains(url) else { return }
        inFlight.insert(url)
        defer { inFlight.remove(url) }

        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 4)
        request.setValue("image/png,image/x-icon,image/*;q=0.8", forHTTPHeaderField: "Accept")
        let redirectDelegate = SameHostRedirectDelegate(
            expectedHost: resolved.expectedHost,
            allowHTTP: resolved.allowHTTP
        )

        do {
            let (data, response) = try await session.data(for: request, delegate: redirectDelegate)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failed.insert(url)
                return
            }
            if let finalURL = response.url,
               FaviconPolicy.normalizedHost(of: finalURL) != resolved.expectedHost {
                failed.insert(url)
                return
            }
            guard !data.isEmpty, data.count <= 512_000,
                  let image = UIImage(data: data),
                  image.size.width >= 4, image.size.height >= 4 else {
                failed.insert(url)
                return
            }
            if images[url] == nil {
                order.append(url)
                if order.count > 120 {
                    let evicted = order.removeFirst()
                    images.removeValue(forKey: evicted)
                }
            }
            images[url] = image
        } catch {
            failed.insert(url)
        }
    }
}

/// Site favicon rendered cleanly with circular white backing and unified `globe` fallback.
struct SiteIconView: View {
    var source: Source
    var size: CGFloat = 16

    @State private var cache = FaviconCache.shared

    var body: some View {
        Group {
            if let image = cache.image(for: source) {
                ZStack {
                    Circle().fill(Color.white)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(max(1.5, size * 0.14))
                }
            } else {
                ZStack {
                    Circle().fill(Color.subtleFill)
                    Image(systemName: "globe")
                        .font(DSFont.caption)
                        .imageScale(.small)
                        .foregroundStyle(Color.tertiaryText)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().stroke(Color.hairline.opacity(0.6), lineWidth: 0.5))
        .task(id: FaviconCache.faviconURL(for: source)) {
            await cache.load(for: source)
        }
    }
}

/// Crisp non-overlapping website favicons (max 3), falling back to a single clean `globe` symbol.
struct SiteThumbnails: View {
    var sources: [Source]
    var size: CGFloat = 16

    @State private var cache = FaviconCache.shared

    var body: some View {
        let visibleSources = Array(sources.prefix(3))
        let loaded = visibleSources.compactMap { src in cache.image(for: src).map { (src, $0) } }

        Group {
            if !loaded.isEmpty {
                HStack(spacing: 3) {
                    ForEach(loaded, id: \.0.id) { _, image in
                        ZStack {
                            Circle().fill(Color.white)
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .padding(max(1.5, size * 0.14))
                        }
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.hairline.opacity(0.6), lineWidth: 0.5))
                    }
                }
            } else {
                Image(systemName: "globe")
                    .font(DSFont.meta)
                    .imageScale(.small)
                    .foregroundStyle(Color.tertiaryText)
                    .frame(width: size, height: size)
            }
        }
        .task(id: visibleSources.map(\.url)) {
            for src in visibleSources {
                await cache.load(for: src)
            }
        }
    }
}

/// Haptics Policy:
/// Sensory feedback is declared solely via SwiftUI `.sensoryFeedback` on meaningful state changes
/// where visual attention may be elsewhere (send, toggle switches, model switch, voice toggle,
/// branch switch, copy success, toast error/success). Navigation actions (selecting sessions,
/// opening/closing drawer or settings, scrolling, expanding timelines) remain silent.
