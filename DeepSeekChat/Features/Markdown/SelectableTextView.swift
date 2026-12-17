import SwiftUI
import UIKit

/// Message-level actions listed beside the system's text selection actions (Copy / Look Up / Translate /
/// Writing Tools) inside `UITextView.editMenuForTextIn`.
@MainActor
struct MessageEditMenuActions {
    /// What can be done with the whole message, in menu order. The menu bar shows only the first few until ">"
    /// is tapped, so what people reach for goes first.
    var message: [MessageMenuItem] = []
    /// What can be done with the reply itself (read aloud, regenerate): its own group, after the rest.
    var reply: [MessageMenuItem] = []

    var isEmpty: Bool { message.isEmpty && reply.isEmpty }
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
            func menuAction(_ item: MessageMenuItem) -> UIAction {
                let run = item.action
                return UIAction(title: item.title, image: UIImage(systemName: item.systemImage)) { _ in
                    Task { @MainActor in run() }
                }
            }
            let message = editActions.message.map(menuAction)
            let reply = editActions.reply.map(menuAction)
            guard !message.isEmpty || !reply.isEmpty else { return nil }

            // On the bar, only what fits its first page shows until ">" is tapped: Copy for the selection leads
            // (it is why one selects text), then the message's own actions, then Look Up, Translate and the rest.
            let selectionEdit = suggestedActions.first { ($0 as? UIMenu)?.identifier == .standardEdit }
            let others = suggestedActions.filter { $0 !== selectionEdit }
            var groups: [UIMenuElement] = []
            if let selectionEdit { groups.append(selectionEdit) }
            if !message.isEmpty { groups.append(UIMenu(title: "", options: .displayInline, children: message)) }
            if !reply.isEmpty { groups.append(UIMenu(title: "", options: .displayInline, children: reply)) }
            return UIMenu(children: groups + others)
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
                result.append(NSAttributedString(string: padsInlineCode ? "\u{202F}\(code)\u{202F}" : code, attributes: attrs))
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
                guard let source = sources.first(where: { $0.index == index }) else { return }
                if result.length > 0 {
                    let gap = lastWasCitation ? "\u{2060}\u{00A0}\u{2060}" : "\u{2060}\u{202F}\u{2060}"
                    result.append(NSAttributedString(string: gap, attributes: [.font: baseFont]))
                }
                let chip = CitationChipArtist.shared.art(for: source, fontSize: fontSize, isDark: isDark)
                let attachment = NSTextAttachment()
                attachment.image = chip.full
                attachment.bounds = CGRect(origin: CGPoint(x: 0, y: chip.baselineOffset), size: chip.size)
                attachment.accessibilityLabel = "[\(index)] \(CitationChipArtist.displayName(for: source))"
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

