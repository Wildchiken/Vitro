import Observation
import SwiftUI
import UIKit

// MARK: - DeepSeek Bluish-Neutral Design Tokens (ported from chat-demo theme.css)

extension Color {
    /// Dynamic color resolved from a pure-Swift `DSPalette.ColorToken`.
    init(_ token: DSPalette.ColorToken) {
        self.init(
            light: token.light,
            dark: token.dark,
            lightHighContrast: token.lightHighContrast,
            darkHighContrast: token.darkHighContrast,
            lightAlpha: token.lightAlpha,
            darkAlpha: token.darkAlpha
        )
    }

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

    /// Official DeepSeek primary brand blue (`#4D6BFE`).
    static let brand = Color(DSPalette.brand)
    /// Higher-contrast brand accent for foreground text & active labels.
    static let brandText = Color(DSPalette.brandText)
    /// User message bubble (`#EFF4FF` Light / `#2A2D36` Dark).
    static let userBubble = Color(DSPalette.userBubble)
    /// Primary editorial reading canvas (`#FFFFFF` Light / `#18191D` Dark matte charcoal).
    static let chatBackground = Color(DSPalette.chatBackground)
    /// Sidebar / drawer rail surface (`#F7F8FA` Light / elevated `#1D1F26` Dark).
    static let sidebarBackground = Color(DSPalette.sidebarBackground)
    /// Active session row pill in sidebar.
    static let sidebarActive = Color(DSPalette.sidebarActive)
    /// Elevated clean card surface.
    static let elevatedFill = Color(DSPalette.elevatedFill)
    /// Crisp elevated floating composer card (`#FFFFFF` Light / `#24262C` Dark).
    static let composerBackground = Color(DSPalette.composerBackground)
    /// Grouped settings backdrop & card rows.
    static let settingsBackground = Color(DSPalette.settingsBackground)
    static let settingsCardFill = Color(DSPalette.settingsCardFill)
    /// Primary ink (`#1A1D24` / `#ECEEF2`).
    static let primaryText = Color(DSPalette.primaryText)
    /// Secondary ink for metadata, thinking text, and inactive controls.
    static let secondaryText = Color(DSPalette.secondaryText)
    /// Tertiary ink for subtle caveats, timestamps, and citation counters.
    static let tertiaryText = Color(DSPalette.tertiaryText)
    /// Soft cool neutral fill for thinking pill, suggestion pills, and resting surfaces.
    static let subtleFill = Color(DSPalette.subtleFill)
    /// Inline code chip background.
    static let inlineCodeFill = Color(DSPalette.inlineCodeFill)
    /// Seamless code block body & header surface.
    static let codeBlockBackground = Color(DSPalette.codeBlockBackground)
    static let codeBlockHeader = Color(DSPalette.codeBlockHeader)
    /// Crisp 1px cool divider / stroke.
    static let hairline = Color(DSPalette.hairline)
    /// Muted connector line (thinking vertical thread & step rules).
    static let dimmedLine = Color(DSPalette.dimmedLine)
    /// Selected toggle chip & tonal fill (`#EBF0FF` / `#222E52`).
    static let toggleOnFill = Color(DSPalette.toggleOnFill)
    static let toggleOnBorder = Color(DSPalette.toggleOnBorder)
    /// Borderless tonal chip fills inside floating composer.
    static let glassTintChip = Color(DSPalette.glassTintChip)
    static let glassIdleChip = Color(DSPalette.glassIdleChip)
    /// Semantic status inks and tonal pill fills.
    static let errorText = Color(DSPalette.errorText)
    static let errorFill = Color(DSPalette.errorFill)
    static let successText = Color(DSPalette.successText)
    static let successFill = Color(DSPalette.successFill)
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

/// Unified continuous corner radius tokens.
enum DSRadius {
    static let xs: CGFloat = 6
    static let sm: CGFloat = 10
    static let md: CGFloat = 14
    static let lg: CGFloat = 20
    static let xl: CGFloat = 26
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
    static let streamReveal = Animation.easeOut(duration: 0.22)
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

    /// Backwards-compatible alias delegating to `floatingGlass`.
    func adaptiveGlass<S: Shape>(in shape: S, interactive: Bool = false, tint: Color? = nil) -> some View {
        floatingGlass(in: shape, interactive: interactive, tint: tint)
    }

    func adaptiveGlass(interactive: Bool = false, tint: Color? = nil) -> some View {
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

    /// Subtle trailing fade mask for horizontally overflowing content (e.g. unwrapped code blocks).
    func trailingScrollFade(active: Bool, width: CGFloat = 22) -> some View {
        mask {
            if active {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: width)
                }
            } else {
                Rectangle()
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

/// Groups nearby floating glass controls so shapes merge smoothly on iOS 26+.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

// MARK: - Small shared views

/// Vitro geometric Liquid Glass mark wrapper kept compatible with existing call sites.
struct BrandMark: View {
    var size: CGFloat = 44

    var body: some View {
        VitroBrandMark(size: size)
    }
}

/// Smooth editorial text-tone shimmer for active status labels ("正在思考" / "正在搜索").
struct Shimmer: ViewModifier {
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        if active && !reduceMotion {
            content
                .overlay {
                    GeometryReader { proxy in
                        LinearGradient(
                            colors: [.clear, Color(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.72, darkAlpha: 0.78), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(24, proxy.size.width * 0.55))
                        .offset(x: phase * proxy.size.width * 1.45)
                        .blendMode(.sourceAtop)
                    }
                    .allowsHitTesting(false)
                }
                .compositingGroup()
                .onAppear {
                    phase = -1
                    withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) { phase = 1 }
                }
                .onChange(of: active) { _, isActive in
                    if isActive {
                        phase = -1
                        withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) { phase = 1 }
                    }
                }
        } else {
            content
        }
    }
}

extension View {
    func shimmering(_ active: Bool) -> some View { modifier(Shimmer(active: active)) }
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
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        self.session = URLSession(configuration: config)
    }

    static func faviconURL(for source: Source) -> URL? {
        if let icon = source.siteIcon,
           let url = URL(string: icon),
           let scheme = url.scheme?.lowercased(),
           scheme == "http" || scheme == "https",
           url.host?.isEmpty == false {
            return url
        }
        guard let pageURL = URL(string: source.url),
              let host = pageURL.host,
              !host.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        components.path = "/favicon.ico"
        return components.url
    }

    func image(for source: Source) -> UIImage? {
        guard let url = Self.faviconURL(for: source) else { return nil }
        return images[url]
    }

    func load(for source: Source) async {
        guard let url = Self.faviconURL(for: source) else { return }
        guard images[url] == nil, !inFlight.contains(url), !failed.contains(url) else { return }
        inFlight.insert(url)
        defer { inFlight.remove(url) }

        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 4)
        request.setValue("image/png,image/x-icon,image/*;q=0.8", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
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
