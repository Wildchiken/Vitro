import SwiftUI

/// In the environment while Markdown is drawn into a still picture with `ImageRenderer`, which cannot draw scroll
/// views, UIKit text views or web views. Each block view draws a static form of itself instead, with nothing cut off.
@MainActor
final class MarkdownImageExport {
    /// The width a reply gets, for blocks that size their text to it.
    let contentWidth: CGFloat
    /// Formulas met without a rendered picture. The exporter renders them and draws again.
    private(set) var missingMath: Set<MathRenderKey> = []

    init(contentWidth: CGFloat) {
        self.contentWidth = contentWidth
    }

    func needs(_ key: MathRenderKey) {
        guard !MathSnapshotStore.shared.hasFailed(key) else { return }
        missingMath.insert(key)
    }
}

extension EnvironmentValues {
    @Entry var markdownImageExport: MarkdownImageExport?
}

/// Draws the attributed string the chat's text view shows, so a still picture breaks lines, spaces formulas and
/// shades inline code the same way. SwiftUI's `Text` does each of those differently.
struct StillAttributedText: View {
    var attributedText: NSAttributedString

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let traits = UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light)
        Sizing(attributedText: attributedText) {
            Canvas { context, size in
                context.withCGContext { cgContext in
                    UIGraphicsPushContext(cgContext)
                    // The string's colors are dynamic: without this they would follow the phone's appearance.
                    traits.performAsCurrent {
                        attributedText.draw(
                            with: CGRect(origin: .zero, size: size), options: Self.drawing, context: nil
                        )
                    }
                    UIGraphicsPopContext()
                }
            }
        }
        .accessibilityLabel(attributedText.string)
    }

    private static let drawing: NSStringDrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]

    private struct Sizing: Layout {
        // `Layout` is `Sendable`; the string is not changed once built.
        nonisolated(unsafe) var attributedText: NSAttributedString

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let width = proposal.width ?? .greatestFiniteMagnitude
            let bounds = attributedText.boundingRect(
                with: CGSize(width: width, height: .greatestFiniteMagnitude), options: drawing, context: nil
            )
            return CGSize(width: min(width, ceil(bounds.width)), height: ceil(bounds.height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}
