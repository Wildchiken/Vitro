import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The composer's text input: a `UITextView` so the system Paste command (edit menu, ⌘V) can take images and
/// files, which a SwiftUI `TextField` silently drops.
///
/// - Grows from one line up to `maxLines`, then scrolls.
/// - Hardware Return sends (Shift-Return inserts a newline); the on-screen Return key always inserts a newline.
/// - Text set from outside (voice transcript, restored draft) never interrupts an in-progress IME composition.
struct ComposerTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    var placeholder: String
    var maxLines: Int = 6
    /// Called for hardware Return; returns true when it sent the message.
    var onSubmit: () -> Bool
    /// Called when the user pastes images or files; receives the pasteboard item providers.
    var onPasteAttachments: ([NSItemProvider]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> ComposerUITextView {
        let view = ComposerUITextView()
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.font = UIFont.preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        view.maximumContentSizeCategory = .accessibilityLarge // same cap as before (AX2)
        view.textColor = .label
        view.tintColor = UIColor(named: "AccentColor") ?? .tintColor
        view.textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
        view.textContainer.lineFragmentPadding = 0
        view.isScrollEnabled = false
        view.showsVerticalScrollIndicator = true
        view.returnKeyType = .default
        view.autocorrectionType = .default
        view.smartInsertDeleteType = .default
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.accessibilityIdentifier = "composer.textField"
        view.placeholder = placeholder
        view.text = text
        view.onSubmit = { [weak coordinator = context.coordinator] in coordinator?.parent.onSubmit() ?? false }
        view.onPasteAttachments = { [weak coordinator = context.coordinator] providers in
            coordinator?.parent.onPasteAttachments(providers)
        }
        return view
    }

    func updateUIView(_ view: ComposerUITextView, context: Context) {
        context.coordinator.parent = self
        view.placeholder = placeholder
        // Never overwrite while the user is composing with an input method (pinyin, kana…).
        if view.markedTextRange == nil, view.text != text {
            view.text = text
            view.refreshPlaceholder()
            view.invalidateIntrinsicContentSize()
        }
        // Focus changes go through the next run loop: becoming first responder during a SwiftUI update
        // re-enters layout.
        if isFocused != view.isFirstResponder {
            let wantsFocus = isFocused
            DispatchQueue.main.async {
                if wantsFocus, view.window != nil, !view.isFirstResponder {
                    view.becomeFirstResponder()
                } else if !wantsFocus, view.isFirstResponder {
                    view.resignFirstResponder()
                }
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView view: ComposerUITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let font = view.font ?? UIFont.preferredFont(forTextStyle: .body)
        let insets = view.textContainerInset.top + view.textContainerInset.bottom
        let maxHeight = ceil(font.lineHeight * CGFloat(maxLines) + insets)
        let fitting = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        let shouldScroll = fitting > maxHeight
        if view.isScrollEnabled != shouldScroll {
            DispatchQueue.main.async { view.isScrollEnabled = shouldScroll }
        }
        return CGSize(width: width, height: min(ceil(fitting), maxHeight))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ComposerTextView

        init(_ parent: ComposerTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            (textView as? ComposerUITextView)?.refreshPlaceholder()
            if parent.text != textView.text {
                parent.text = textView.text
            }
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if parent.isFocused { parent.isFocused = false }
        }
    }
}

final class ComposerUITextView: UITextView {
    var onSubmit: (() -> Bool)?
    var onPasteAttachments: (([NSItemProvider]) -> Void)?

    private let placeholderLabel = UILabel()

    var placeholder: String = "" {
        didSet {
            placeholderLabel.text = placeholder
            accessibilityHint = nil
            accessibilityLabel = placeholder
        }
    }

    override init(frame: CGRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        placeholderLabel.font = UIFont.preferredFont(forTextStyle: .body)
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = .placeholderText
        placeholderLabel.numberOfLines = 1
        placeholderLabel.isAccessibilityElement = false
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(placeholderLabel)
        NSLayoutConstraint.activate([
            placeholderLabel.leadingAnchor.constraint(equalTo: leadingAnchor),
            placeholderLabel.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            placeholderLabel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var text: String! {
        didSet { refreshPlaceholder() }
    }

    func refreshPlaceholder() {
        placeholderLabel.isHidden = !(text ?? "").isEmpty || markedTextRange != nil
    }

    override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
        super.setMarkedText(markedText, selectedRange: selectedRange)
        refreshPlaceholder()
    }

    // MARK: Paste

    /// True when the pasteboard holds an image or file. Type metadata only, so no paste notice.
    private var pasteboardHasAttachments: Bool {
        AttachmentProcessor.pasteboardHasAttachableContent(.general)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), pasteboardHasAttachments { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        // System Paste (edit menu, ⌘V) is user-initiated, so reading the content here shows no paste prompt.
        if pasteboardHasAttachments, let onPasteAttachments {
            let pasteboard = UIPasteboard.general
            // Images or files win; text that came along with them (a page title, a caption) is dropped.
            onPasteAttachments(pasteboard.itemProviders)
            return
        }
        super.paste(sender)
    }

    // MARK: Hardware keyboard

    /// The Return press that sent a message; its matching end event is swallowed too.
    private var consumedReturnPress: UIPress?

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses {
            guard let key = press.key, key.keyCode == .keyboardReturnOrEnter, markedTextRange == nil else { continue }
            let modifiers = key.modifierFlags.intersection([.shift, .alternate, .control, .command])
            // Shift / Option-Return insert a newline; plain or ⌘-Return send when sending is possible.
            if modifiers.isEmpty || modifiers == .command, onSubmit?() == true {
                consumedReturnPress = press
                return
            }
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let consumed = consumedReturnPress, presses.contains(consumed) {
            consumedReturnPress = nil
            return
        }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let consumed = consumedReturnPress, presses.contains(consumed) {
            consumedReturnPress = nil
            return
        }
        super.pressesCancelled(presses, with: event)
    }
}
