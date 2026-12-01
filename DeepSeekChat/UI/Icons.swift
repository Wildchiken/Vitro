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

/// Vitro mark: two translucent glass panes crossing into a "V" (same geometry as the app icon).
/// The back pane is lighter, so the overlap reads as layered glass. Flat fills only, no gradients.
struct VitroBrandMark: View {
    var size: CGFloat = 36
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tint = colorScheme == .dark ? Color(hex: 0x7088FF) : Color(hex: 0x4D6BFE)
        ZStack {
            VitroPane(leading: true)
                // On black the lighter bar needs more strength, or it reads as a muddy navy.
                .stroke(tint.opacity(colorScheme == .dark ? 0.72 : 0.55), style: StrokeStyle(lineWidth: size * 0.2, lineCap: .round))
            VitroPane(leading: false)
                .stroke(tint.opacity(0.92), style: StrokeStyle(lineWidth: size * 0.2, lineCap: .round))
                .compositingGroup()
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// One bar of the "V", from a top corner to the bottom centre. In a 100-unit box the bars run from
/// (28, 22) / (72, 22) to (50, 78), so with round caps the mark fills the frame edge to edge.
private struct VitroPane: Shape {
    var leading: Bool

    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 100
        let origin = CGPoint(x: rect.midX - 50 * unit, y: rect.midY - 50 * unit)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: origin.x + x * unit, y: origin.y + y * unit) }
        var path = Path()
        path.move(to: point(leading ? 28 : 72, 22))
        path.addLine(to: point(50, 78))
        return path
    }
}
