import SwiftUI

// MARK: - UI icons (SF Symbols)

enum DSIcon: CaseIterable, Hashable, Sendable {
    case menu
    case newChat
    case newChatSmall
    case panelLeft
    case think
    case globe
    case search
    case searchWarning
    case browse
    case browseWarning
    case link
    case arrowUpRight
    case paperclip
    case micOutline
    case micFill
    case send
    case stop
    case copy
    case check
    case checkedSmall
    case refresh
    case speaker
    case edit
    case trash
    case ellipsis
    case close
    case closeSmall
    case chevronDown
    case chevronRight
    case warning
    case settings
    case themeLight
    case themeDark
    case themeSystem
    case data
    case upload
    case download

    /// Native SF Symbol equivalents used to keep system controls aligned with Apple HIG weight and Dynamic Type.
    var systemSymbol: String {
        switch self {
        case .menu: "line.3.horizontal"
        case .think: "atom"
        case .newChat, .newChatSmall: "square.and.pencil"
        case .panelLeft: "sidebar.left"
        case .globe: "globe"
        case .search: "magnifyingglass"
        case .searchWarning, .browseWarning: "exclamationmark.circle"
        case .browse: "safari"
        case .link: "link"
        case .arrowUpRight: "arrow.up.right"
        case .paperclip: "paperclip"
        case .micOutline: "mic"
        case .micFill: "mic.fill"
        case .send: "arrow.up"
        case .stop: "stop.fill"
        case .copy: "doc.on.doc"
        case .check, .checkedSmall: "checkmark"
        case .refresh: "arrow.clockwise"
        case .speaker: "speaker.wave.2"
        case .edit: "pencil"
        case .trash: "trash"
        case .ellipsis: "ellipsis"
        case .close, .closeSmall: "xmark"
        case .chevronDown: "chevron.down"
        case .chevronRight: "chevron.right"
        case .warning: "exclamationmark.triangle.fill"
        case .settings: "gearshape"
        case .themeLight: "sun.max"
        case .themeDark: "moon.stars"
        case .themeSystem: "circle.lefthalf.filled"
        case .data: "externaldrive"
        case .upload: "square.and.arrow.up"
        case .download: "square.and.arrow.down"
        }
    }
}

/// Renders an SF Symbol icon scaled with Dynamic Type.
struct DSIconView: View {
    var icon: DSIcon
    var weight: Font.Weight = .medium
    @ScaledMetric private var scaledSize: CGFloat

    init(icon: DSIcon, size: CGFloat = 16, weight: Font.Weight = .medium) {
        self.icon = icon
        self.weight = weight
        _scaledSize = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    init(icon: DSIcon, relativeTo textStyle: Font.TextStyle, size: CGFloat? = nil, weight: Font.Weight = .medium) {
        self.icon = icon
        self.weight = weight
        let defaultSize: CGFloat = switch textStyle {
        case .caption2: 10
        case .caption: 11
        case .footnote: 13
        case .subheadline: 15
        case .body, .headline: 17
        case .title3: 20
        default: 16
        }
        _scaledSize = ScaledMetric(wrappedValue: size ?? defaultSize, relativeTo: textStyle)
    }

    var body: some View {
        Image(systemName: icon.systemSymbol)
            .font(.system(size: scaledSize, weight: icon == .send ? .semibold : weight)) // Scaled via @ScaledMetric
            .frame(width: scaledSize, height: scaledSize)
            .accessibilityHidden(true)
    }
}

/// Organic Apple-proportioned oval speech bubble with droplet tail used by `VitroBrandMark`.
private struct VitroBubbleShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        guard side > 0 else { return Path() }

        // Map 1024x1024 source design coordinates (bubble spans x: 188...856, y: 234...762)
        // cleanly to fill ~90% of `side`, centered in `rect`.
        let scale = (side * 0.90) / 668.0
        let tx = rect.midX - 522.0 * scale
        let ty = rect.midY - 498.0 * scale

        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: tx + x * scale, y: ty + y * scale)
        }

        let cx: CGFloat = 522
        let cy: CGFloat = 492
        let rx: CGFloat = 334
        let ry: CGFloat = 258
        let exp = 2.0 / 2.12

        func ovalPoint(_ deg: Double) -> CGPoint {
            let t = deg * .pi / 180.0
            let c = cos(t)
            let s = sin(t)
            let x = cx + rx * CGFloat(copysign(pow(abs(c), exp), c))
            let y = cy + ry * CGFloat(copysign(pow(abs(s), exp), s))
            return pt(x, y)
        }

        func ovalTangent(_ deg: Double) -> CGPoint {
            let eps = 0.05
            let t1 = deg - eps
            let t2 = deg + eps
            func raw(_ d: Double) -> CGPoint {
                let rad = d * .pi / 180.0
                let c = cos(rad)
                let s = sin(rad)
                return CGPoint(
                    x: cx + rx * CGFloat(copysign(pow(abs(c), exp), c)),
                    y: cy + ry * CGFloat(copysign(pow(abs(s), exp), s))
                )
            }
            let a = raw(t1)
            let b = raw(t2)
            let dx = b.x - a.x
            let dy = b.y - a.y
            let len = hypot(dx, dy)
            return CGPoint(x: dx / len, y: dy / len)
        }

        let startDeg = 105.0
        let endDeg = 148.0
        let pStart = ovalPoint(startDeg)
        let tStart = ovalTangent(startDeg)
        let pEnd = ovalPoint(endDeg)
        let tEnd = ovalTangent(endDeg)

        var path = Path()
        let totalSweep = (360.0 - endDeg) + startDeg
        let steps = 120
        path.move(to: pEnd)
        for i in 1...steps {
            let deg = endDeg + totalSweep * (Double(i) / Double(steps))
            path.addLine(to: ovalPoint(deg))
        }

        path.addCurve(
            to: pt(236, 760),
            control1: CGPoint(x: pStart.x + tStart.x * 34 * scale, y: pStart.y + tStart.y * 34 * scale),
            control2: pt(304, 760)
        )
        path.addCurve(
            to: pt(212, 740),
            control1: pt(214, 762),
            control2: pt(204, 752)
        )
        path.addCurve(
            to: pEnd,
            control1: pt(252, 700),
            control2: CGPoint(x: pEnd.x - tEnd.x * 52 * scale, y: pEnd.y - tEnd.y * 52 * scale)
        )
        path.closeSubpath()
        return path
    }
}

/// Sculpted four-point optical spark aligned with the `Vitro` `#4D6BFE` Liquid Glass app icon.
private struct VitroSparkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        guard side > 0 else { return Path() }

        let scale = (side * 0.90) / 668.0
        let tx = rect.midX - 522.0 * scale
        let ty = rect.midY - 498.0 * scale

        let cx = tx + 526.0 * scale
        let cy = ty + 488.0 * scale
        let r = 134.0 * scale
        let k = r * 0.215

        let top = CGPoint(x: cx, y: cy - r)
        let right = CGPoint(x: cx + r, y: cy)
        let bottom = CGPoint(x: cx, y: cy + r)
        let left = CGPoint(x: cx - r, y: cy)

        var path = Path()
        path.move(to: top)
        path.addCurve(
            to: right,
            control1: CGPoint(x: cx + k, y: cy - r * 0.38),
            control2: CGPoint(x: cx + r * 0.38, y: cy - k)
        )
        path.addCurve(
            to: bottom,
            control1: CGPoint(x: cx + r * 0.38, y: cy + k),
            control2: CGPoint(x: cx + k, y: cy + r * 0.38)
        )
        path.addCurve(
            to: left,
            control1: CGPoint(x: cx - k, y: cy + r * 0.38),
            control2: CGPoint(x: cx - r * 0.38, y: cy + k)
        )
        path.addCurve(
            to: top,
            control1: CGPoint(x: cx - r * 0.38, y: cy - k),
            control2: CGPoint(x: cx - k, y: cy - r * 0.38)
        )
        path.closeSubpath()
        return path
    }
}

/// Original pure-SwiftUI Vitro brand mark (`#4D6BFE` Liquid Glass bubble + porcelain 4-point spark).
struct VitroBrandMark: View {
    var size: CGFloat = 36
    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    var body: some View {
        ZStack {
            VitroBubbleShape()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [Color(hex: 0x4D6BFE, alpha: 0.42), Color(hex: 0x3550D6, alpha: 0.30), Color(hex: 0x1F3299, alpha: 0.22)]
                            : [Color(hex: 0x6E8BFF), Color(hex: 0x4D6BFE), Color(hex: 0x2E4AD9)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(
                    color: isDark ? Color.black.opacity(0.45) : Color(hex: 0x2843C8, alpha: 0.24),
                    radius: max(2, size * 0.11),
                    x: 0,
                    y: max(1, size * 0.05)
                )
                .overlay {
                    VitroBubbleShape()
                        .stroke(
                            LinearGradient(
                                stops: isDark
                                    ? [
                                        .init(color: Color(hex: 0xD6E4FF, alpha: 0.72), location: 0.0),
                                        .init(color: Color(hex: 0x6C8BFF, alpha: 0.16), location: 0.42),
                                        .init(color: Color(hex: 0x7A98FF, alpha: 0.44), location: 1.0)
                                    ]
                                    : [
                                        .init(color: .white.opacity(0.90), location: 0.0),
                                        .init(color: Color(hex: 0xB8CCFF, alpha: 0.22), location: 0.45),
                                        .init(color: Color(hex: 0x9CB5FF, alpha: 0.52), location: 1.0)
                                    ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: max(0.75, size * 0.022)
                        )
                }

            VitroSparkShape()
                .fill(
                    LinearGradient(
                        colors: isDark
                            ? [.white, Color(hex: 0xE6EEFF), Color(hex: 0xBDD0FF)]
                            : [.white, Color(hex: 0xEEF3FF), Color(hex: 0xDCE6FF)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .shadow(
                    color: isDark ? Color(hex: 0x6C8BFF, alpha: 0.46) : Color.white.opacity(0.28),
                    radius: isDark ? max(2, size * 0.10) : max(1, size * 0.04),
                    x: 0,
                    y: 0
                )
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
