import SwiftUI
import UIKit

// MARK: - Citation chips
//
// A citation shows as a small capsule: the site's favicon and its name. Every text path draws the same
// pictures, so the streamed text and the selectable text that replaces it line up exactly.
// While streaming, `StreamRevealRenderer` draws the layers apart: the favicon flies in from the sources
// above the answer, then the capsule and the name fade in around it.

enum CitationChipTiming {
    /// Flight of the favicon from the sources to its place in the text.
    static let flight: Double = 0.52
    /// Pause after landing before the capsule appears.
    static let landPause: Double = 0.085
    static let backgroundFade: Double = 0.18
    static let labelFade: Double = 0.33
    /// The favicon starts this much larger and shrinks to its size as it lands.
    static let startScale: CGFloat = 1.55
    /// Longest flight, in points; farther take-off points are pulled in along the same line.
    static let maxDistance: CGFloat = 220
    static var total: Double { flight + landPause + labelFade }
    /// cubic-bezier(0.4, 0, 0.2, 1)
    static let flightCurve = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.4, y: 0),
        endControlPoint: UnitPoint(x: 0.2, y: 1)
    )
}

/// Marks the run that holds a citation chip, by its citation number.
struct CitationChipAttribute: TextAttribute {
    var index: Int
}

struct CitationChipArt {
    /// The whole chip, for text that is not being revealed.
    var full: UIImage
    var background: UIImage
    /// The name alone, placed where it sits in the chip.
    var label: UIImage
    var icon: UIImage
    var size: CGSize
    var iconFrame: CGRect
    /// The chip's bottom edge relative to the text baseline (upward positive), as in `NSTextAttachment.bounds`.
    var baselineOffset: CGFloat
}

@MainActor
final class CitationChipArtist {
    static let shared = CitationChipArtist()

    private struct Key: Hashable {
        var url: String
        var name: String
        var fontBucket: Int
        var isDark: Bool
        var hasIcon: Bool
    }

    private var cache: [Key: CitationChipArt] = [:]

    /// Short site name: the server's name, else the host without `www.`.
    static func displayName(for source: Source) -> String {
        var name = source.siteName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty, let host = URL(string: source.url)?.host { name = host }
        if name.lowercased().hasPrefix("www.") { name = String(name.dropFirst(4)) }
        if name.count > 18 { name = String(name.prefix(17)) + "…" }
        return name
    }

    func art(for source: Source, fontSize: CGFloat, isDark: Bool) -> CitationChipArt {
        let favicon = FaviconCache.shared.image(for: source)
        let name = Self.displayName(for: source)
        let key = Key(
            url: source.url, name: name, fontBucket: Int((fontSize * 10).rounded()),
            isDark: isDark, hasIcon: favicon != nil
        )
        if let existing = cache[key] { return existing }

        let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let fill = UIColor(Color.subtleFill).resolvedColor(with: traits)
        let ink = UIColor(Color.secondaryText).resolvedColor(with: traits)
        let faint = UIColor(Color.tertiaryText).resolvedColor(with: traits)
        let hairline = UIColor(Color.hairline).resolvedColor(with: traits).withAlphaComponent(0.6)

        let labelFont = UIFont.systemFont(ofSize: max(10, round(fontSize * 0.72)), weight: .medium)
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: ink]
        let labelSize = (name as NSString).size(withAttributes: labelAttrs)
        let height = max(16, round(fontSize * 1.06))
        let inset: CGFloat = 2
        let iconSide = height - inset * 2
        let size = CGSize(width: ceil(inset + iconSide + 4 + labelSize.width + 7), height: height)
        let iconFrame = CGRect(x: inset, y: inset, width: iconSide, height: iconSide)
        let labelOrigin = CGPoint(x: iconFrame.maxX + 4, y: (height - labelSize.height) / 2)

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        func render(_ size: CGSize, _ draw: (CGRect) -> Void) -> UIImage {
            UIGraphicsImageRenderer(size: size, format: format).image { _ in draw(CGRect(origin: .zero, size: size)) }
        }

        let drawBackground = { (rect: CGRect) in
            fill.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2).fill()
        }
        let drawLabel = { (name as NSString).draw(at: labelOrigin, withAttributes: labelAttrs) }
        let drawIcon = { (rect: CGRect) in
            let circle = UIBezierPath(ovalIn: rect)
            if let favicon {
                UIColor.white.setFill()
                circle.fill()
                let pad = max(1.5, rect.width * 0.14)
                favicon.draw(in: rect.insetBy(dx: pad, dy: pad))
            } else {
                fill.setFill()
                circle.fill()
                let config = UIImage.SymbolConfiguration(pointSize: rect.width * 0.62, weight: .medium)
                if let globe = UIImage(systemName: "globe", withConfiguration: config)?
                    .withTintColor(faint, renderingMode: .alwaysOriginal) {
                    let g = globe.size
                    globe.draw(in: CGRect(x: rect.midX - g.width / 2, y: rect.midY - g.height / 2, width: g.width, height: g.height))
                }
            }
            hairline.setStroke()
            let ring = UIBezierPath(ovalIn: rect.insetBy(dx: 0.25, dy: 0.25))
            ring.lineWidth = 0.5
            ring.stroke()
        }

        let capHeight = UIFont.systemFont(ofSize: fontSize).capHeight
        let art = CitationChipArt(
            full: render(size) { rect in
                drawBackground(rect)
                drawLabel()
                drawIcon(iconFrame)
            },
            background: render(size) { drawBackground($0) },
            label: render(size) { _ in drawLabel() },
            icon: render(iconFrame.size) { drawIcon($0) },
            size: size,
            iconFrame: iconFrame,
            baselineOffset: round((capHeight - height) / 2)
        )
        if cache.count > 160 { cache.removeAll() }
        cache[key] = art
        return art
    }
}

// MARK: - Flight origin

/// Where citation favicons take off: the sources shown above the answer, in the reply's coordinate space.
@MainActor
@Observable
final class CitationFlightOrigin {
    static let space = "citationFlight"
    /// Used while no source stack is on screen (for example when the steps are collapsed): the reply's header.
    static let fallback = CGPoint(x: 10, y: 10)

    var point: CGPoint?
}

extension EnvironmentValues {
    @Entry var citationFlightOrigin: CitationFlightOrigin?
}
