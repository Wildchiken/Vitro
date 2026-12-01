import SwiftUI
import UIKit

/// Context-aware message-level actions surfaced alongside native system text selection actions
/// (Copy / Look Up / Translate / Writing Tools) inside `UITextView.editMenuForTextIn`.
@MainActor
struct MessageEditMenuActions {
    var copyAllTitle: String?
    var onCopyAll: (@MainActor () -> Void)?
    var readAloudTitle: String?
    var readAloudIcon: String?
    var onReadAloud: (@MainActor () -> Void)?
    var regenerateTitle: String?
    var onRegenerate: (@MainActor () -> Void)?
    var editTitle: String?
    var onEdit: (@MainActor () -> Void)?
    /// Further message-level items (quote, share, select for image), listed after the built-in ones.
    var more: [MessageMenuItem] = []

    var isEmpty: Bool {
        onCopyAll == nil && onReadAloud == nil && onRegenerate == nil && onEdit == nil && more.isEmpty
    }
}

struct MessageMenuItem {
    var title: String
    var systemImage: String
    var action: @MainActor () -> Void
}

private struct MessageEditMenuActionsKey: EnvironmentKey {
    static var defaultValue: MessageEditMenuActions {
        MainActor.assumeIsolated { MessageEditMenuActions() }
    }
}

extension EnvironmentValues {
    var messageEditMenuActions: MessageEditMenuActions {
        get { self[MessageEditMenuActionsKey.self] }
        set { self[MessageEditMenuActionsKey.self] = newValue }
    }
}

// MARK: - Inline Selectable UITextView Representable

/// Native read-only `UITextView` wrapper supporting word-level selection handles,
/// Look Up / Translate / Writing Tools, citation link taps, and pixel-accurate `sizeThatFits`
/// sizing inside SwiftUI `LazyVStack` containers.
struct SelectableAttributedText: UIViewRepresentable {
    var attributedText: NSAttributedString
    var renderSignature: Int
    var fillAvailableWidth: Bool = true
    var accessibilitySummary: String? = nil

    @Environment(\.messageEditMenuActions) private var editActions
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> Coordinator {
        Coordinator(editActions: editActions, openURL: openURL)
    }

    func makeUIView(context: Context) -> AutoSizingSelectableTextView {
        let view = AutoSizingSelectableTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        // Set directly, as in the composer: an inherited tint leaves the selection handles black.
        view.tintColor = UIColor(named: "AccentColor") ?? .tintColor
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.dataDetectorTypes = []
        view.adjustsFontForContentSizeCategory = false
        view.linkTextAttributes = [.foregroundColor: UIColor(Color.brandText)]
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.required, for: .vertical)
        view.attributedText = attributedText
        context.coordinator.renderSignature = renderSignature
        if let accessibilitySummary {
            view.accessibilityValue = accessibilitySummary
        }
        return view
    }

    func updateUIView(_ uiView: AutoSizingSelectableTextView, context: Context) {
        context.coordinator.editActions = editActions
        context.coordinator.openURL = openURL
        if context.coordinator.renderSignature != renderSignature {
            context.coordinator.renderSignature = renderSignature
            uiView.attributedText = attributedText
            uiView.invalidateIntrinsicContentSize()
        }
        if let accessibilitySummary, uiView.accessibilityValue != accessibilitySummary {
            uiView.accessibilityValue = accessibilitySummary
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: AutoSizingSelectableTextView, context: Context) -> CGSize? {
        if context.coordinator.renderSignature != renderSignature {
            uiView.attributedText = attributedText
            context.coordinator.renderSignature = renderSignature
        }
        if let proposedWidth = proposal.width, proposedWidth.isFinite, proposedWidth > 0 {
            let fitting = uiView.sizeThatFits(CGSize(width: proposedWidth, height: .greatestFiniteMagnitude))
            let width = fillAvailableWidth ? proposedWidth : min(proposedWidth, ceil(fitting.width))
            return CGSize(width: max(1, width), height: max(1, ceil(fitting.height)))
        }
        let unconstrained = uiView.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        return CGSize(width: max(1, ceil(unconstrained.width)), height: max(1, ceil(unconstrained.height)))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var editActions: MessageEditMenuActions
        var openURL: OpenURLAction
        var renderSignature: Int = 0

        init(editActions: MessageEditMenuActions, openURL: OpenURLAction) {
            self.editActions = editActions
            self.openURL = openURL
        }

        func textView(
            _ textView: UITextView,
            primaryActionFor textItem: UITextItem,
            defaultAction: UIAction
        ) -> UIAction? {
            let resolvedURL: URL? = switch textItem.content {
            case let .link(url): url
            case .textAttachment:
                textView.attributedText.attribute(.link, at: textItem.range.location, effectiveRange: nil) as? URL
            case .tag:
                nil
            @unknown default:
                nil
            }

            guard let url = resolvedURL else {
                return defaultAction
            }
            if url.scheme == "citation" {
                let handler = openURL
                return UIAction { _ in
                    Task { @MainActor in
                        handler(url)
                    }
                }
            }
            if let scheme = url.scheme?.lowercased(), ["http", "https", "mailto"].contains(scheme) {
                return defaultAction
            }
            return nil
        }

        func textView(
            _ textView: UITextView,
            menuConfigurationFor textItem: UITextItem,
            defaultMenu: UIMenu
        ) -> UITextItem.MenuConfiguration? {
            if case let .link(url) = textItem.content, url.scheme == "citation" {
                return nil
            }
            if case .textAttachment = textItem.content,
               let url = textView.attributedText.attribute(.link, at: textItem.range.location, effectiveRange: nil) as? URL,
               url.scheme == "citation" {
                return nil
            }
            return UITextItem.MenuConfiguration(menu: defaultMenu)
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            var extras: [UIMenuElement] = []
            if let title = editActions.copyAllTitle, let action = editActions.onCopyAll {
                extras.append(UIAction(title: title, image: UIImage(systemName: "doc.on.doc")) { _ in
                    Task { @MainActor in action() }
                })
            }
            if let title = editActions.readAloudTitle, let action = editActions.onReadAloud {
                let icon = editActions.readAloudIcon ?? "speaker.wave.2"
                extras.append(UIAction(title: title, image: UIImage(systemName: icon)) { _ in
                    Task { @MainActor in action() }
                })
            }
            if let title = editActions.editTitle, let action = editActions.onEdit {
                extras.append(UIAction(title: title, image: UIImage(systemName: "pencil")) { _ in
                    Task { @MainActor in action() }
                })
            }
            if let title = editActions.regenerateTitle, let action = editActions.onRegenerate {
                extras.append(UIAction(title: title, image: UIImage(systemName: "arrow.clockwise")) { _ in
                    Task { @MainActor in action() }
                })
            }
            for item in editActions.more {
                let action = item.action
                extras.append(UIAction(title: item.title, image: UIImage(systemName: item.systemImage)) { _ in
                    Task { @MainActor in action() }
                })
            }
            guard !extras.isEmpty else { return nil }
            let messageGroup = UIMenu(title: "", options: .displayInline, children: extras)
            // Message actions first, so Edit / Copy full message are on the first page of the edit menu.
            return UIMenu(children: [messageGroup] + suggestedActions)
        }
    }
}

final class AutoSizingSelectableTextView: UITextView {
    override var canBecomeFirstResponder: Bool { true }
}

// MARK: - NSAttributedString Builders

@MainActor
enum MarkdownAttributedBuilder {
    static func plainUserMessage(_ text: String, fontSize: CGFloat) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = MarkdownStyle.body.lineSpacing
        let attributes: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: fontSize, weight: .regular),
            .foregroundColor: UIColor(Color.primaryText),
            .paragraphStyle: paragraph
        ]
        return NSAttributedString(string: text, attributes: attributes)
    }

    static func build(
        nodes: [MarkdownInline],
        fontSize: CGFloat,
        weight: Font.Weight,
        style: MarkdownStyle,
        sources: [Source],
        isDark: Bool,
        renderedMath: [MathRenderKey: MathSnapshot],
        padsInlineCode: Bool = true
    ) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let baseUIWeight = uiFontWeight(weight)
        let baseFont = makeFont(size: fontSize, weight: baseUIWeight, italic: false)
        let textColor = UIColor(style.textColor)
        let muted = (style == .thinking)
        var lastWasCitation = false

        func append(_ node: MarkdownInline, italic: Bool, bold: Bool, strike: Bool, linkURL: URL?) {
            switch node {
            case let .text(str):
                if !str.isEmpty && lastWasCitation {
                    if CitationTypography.needsTrailingSpace(before: str) {
                        result.append(NSAttributedString(string: "\u{2005}", attributes: [.font: baseFont, .foregroundColor: textColor]))
                    }
                    lastWasCitation = false
                }
                let uiWeight = bold ? UIFont.Weight.semibold : baseUIWeight
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: makeFont(size: fontSize, weight: uiWeight, italic: italic),
                    .foregroundColor: linkURL != nil ? UIColor(Color.brandText) : textColor
                ]
                if strike { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let linkURL {
                    attrs[.link] = linkURL
                    attrs[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
                result.append(NSAttributedString(string: str, attributes: attrs))
                if !str.isEmpty {
                    lastWasCitation = false
                }

            case .softBreak, .hardBreak:
                result.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .foregroundColor: textColor]))
                lastWasCitation = false

            case let .code(code):
                if lastWasCitation {
                    result.append(NSAttributedString(string: "\u{2005}", attributes: [.font: baseFont, .foregroundColor: textColor]))
                    lastWasCitation = false
                }
                let mono = UIFont.monospacedSystemFont(ofSize: max(11, fontSize * 0.875), weight: .regular)
                var attrs: [NSAttributedString.Key: Any] = [
                    .font: mono,
                    .foregroundColor: textColor,
                    .backgroundColor: UIColor(Color.inlineCodeFill)
                ]
                if let linkURL { attrs[.link] = linkURL }
                result.append(NSAttributedString(string: padsInlineCode ? "\u{00A0}\(code)\u{00A0}" : code, attributes: attrs))
                lastWasCitation = false

            case let .emphasis(children):
                children.forEach { append($0, italic: true, bold: bold, strike: strike, linkURL: linkURL) }

            case let .strong(children):
                children.forEach { append($0, italic: italic, bold: true, strike: strike, linkURL: linkURL) }

            case let .strikethrough(children):
                children.forEach { append($0, italic: italic, bold: bold, strike: true, linkURL: linkURL) }

            case let .link(rawURL, _, children):
                let resolved = linkURL ?? safeLinkURL(rawURL)
                children.forEach { append($0, italic: italic, bold: bold, strike: strike, linkURL: resolved) }

            case let .image(_, alt):
                if !alt.isEmpty {
                    if lastWasCitation {
                        if CitationTypography.needsTrailingSpace(before: alt) {
                            result.append(NSAttributedString(string: "\u{2005}", attributes: [.font: baseFont, .foregroundColor: textColor]))
                        }
                        lastWasCitation = false
                    }
                    let uiWeight = bold ? UIFont.Weight.semibold : baseUIWeight
                    result.append(NSAttributedString(string: alt, attributes: [
                        .font: makeFont(size: fontSize, weight: uiWeight, italic: italic),
                        .foregroundColor: linkURL != nil ? UIColor(Color.brandText) : textColor
                    ]))
                    lastWasCitation = false
                }

            case let .math(tex):
                if lastWasCitation {
                    result.append(NSAttributedString(string: "\u{2005}", attributes: [.font: baseFont, .foregroundColor: textColor]))
                    lastWasCitation = false
                }
                let key = MathRenderKey(latex: tex, displayMode: false, fontSize: fontSize, isDark: isDark, isMuted: muted)
                if MathSnapshotStore.shared.hasFailed(key) {
                    let mono = UIFont.monospacedSystemFont(ofSize: max(11, fontSize * 0.875), weight: .regular)
                    result.append(NSAttributedString(string: tex, attributes: [
                        .font: mono,
                        .foregroundColor: textColor
                    ]))
                } else {
                    let snap = renderedMath[key]
                        ?? MathSnapshotStore.shared.cachedSnapshot(for: key)
                        ?? MathSnapshotStore.placeholderSnapshot(for: key)
                    let attachment = NSTextAttachment()
                    attachment.image = snap.image
                    attachment.bounds = CGRect(x: 0, y: snap.baselineOffset, width: snap.size.width, height: snap.size.height)
                    attachment.accessibilityLabel = tex
                    let attrStr = NSMutableAttributedString(attachment: attachment)
                    attrStr.addAttribute(.font, value: baseFont, range: NSRange(location: 0, length: attrStr.length))
                    result.append(attrStr)
                }
                lastWasCitation = false

            case let .citation(index):
                guard sources.contains(where: { $0.index == index }) else { return }
                if result.length > 0 {
                    let gap = lastWasCitation ? "\u{2060}\u{00A0}\u{2060}" : "\u{2060}\u{202F}\u{2060}"
                    result.append(NSAttributedString(string: gap, attributes: [.font: baseFont]))
                }
                let badge = CitationBadgeCache.shared.badge(index: index, fontSize: fontSize, isDark: isDark)
                let attachment = NSTextAttachment()
                attachment.image = badge.image
                let yOffset = round((baseFont.capHeight - badge.size.height) / 2) + 1
                attachment.bounds = CGRect(x: 0, y: yOffset, width: badge.size.width, height: badge.size.height)
                attachment.accessibilityLabel = "[\(index)]"
                let attrStr = NSMutableAttributedString(attachment: attachment)
                if let url = URL(string: "citation://\(index)") {
                    attrStr.addAttribute(.link, value: url, range: NSRange(location: 0, length: attrStr.length))
                }
                result.append(attrStr)
                result.append(NSAttributedString(string: "\u{2060}", attributes: [.font: baseFont]))
                lastWasCitation = true
            }
        }

        for node in nodes {
            append(node, italic: false, bold: false, strike: false, linkURL: nil)
        }

        if result.length > 0 {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = style.lineSpacing
            result.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: result.length))
        }
        return result
    }

    private static func makeFont(size: CGFloat, weight: UIFont.Weight, italic: Bool) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        guard italic, let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) else {
            return base
        }
        return UIFont(descriptor: descriptor, size: size)
    }

    private static func uiFontWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .semibold: .semibold
        case .medium: .medium
        case .bold: .bold
        case .heavy: .heavy
        case .light: .light
        case .thin: .thin
        case .ultraLight: .ultraLight
        case .black: .black
        default: .regular
        }
    }

    private static func safeLinkURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased() else { return nil }
        if scheme == "http" || scheme == "https" {
            return url.host?.isEmpty == false ? url : nil
        }
        if scheme == "mailto" { return url }
        return nil
    }
}

@MainActor
private final class CitationBadgeCache {
    static let shared = CitationBadgeCache()

    private struct Key: Hashable {
        var index: Int
        var fontBucket: Int
        var isDark: Bool
    }

    struct Entry {
        var image: UIImage
        var size: CGSize
    }

    private var cache: [Key: Entry] = [:]

    func badge(index: Int, fontSize: CGFloat, isDark: Bool) -> Entry {
        let fontBucket = Int((fontSize * 10).rounded())
        let key = Key(index: index, fontBucket: fontBucket, isDark: isDark)
        if let existing = cache[key] { return existing }

        let labelText = "\(index)"
        let badgeFontSize = max(10, round(fontSize * 0.62))
        let baseFont = UIFont.systemFont(ofSize: badgeFontSize, weight: .semibold)
        let roundedDescriptor = baseFont.fontDescriptor.withDesign(.rounded) ?? baseFont.fontDescriptor
        let font = UIFont(descriptor: roundedDescriptor, size: badgeFontSize)
        let traits = UITraitCollection(userInterfaceStyle: isDark ? .dark : .light)
        let resolvedTextColor = UIColor(Color.brandText).resolvedColor(with: traits)
        let resolvedFillColor = UIColor(Color.toggleOnFill).resolvedColor(with: traits)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: resolvedTextColor
        ]
        let textSize = (labelText as NSString).size(withAttributes: attrs)
        let pillHeight = max(14, ceil(textSize.height + 3))
        let pillWidth = max(pillHeight + 1, ceil(textSize.width + 8))
        let size = CGSize(width: pillWidth, height: pillHeight)

        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            let rect = CGRect(origin: .zero, size: size)
            resolvedFillColor.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: pillHeight / 2).fill()

            let drawPoint = CGPoint(
                x: (size.width - textSize.width) / 2,
                y: (size.height - textSize.height) / 2
            )
            (labelText as NSString).draw(at: drawPoint, withAttributes: attrs)
        }
        let entry = Entry(image: image, size: size)
        if cache.count > 128 { cache.removeAll() }
        cache[key] = entry
        return entry
    }
}
