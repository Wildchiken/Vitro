import SwiftUI
import UIKit

/// Messages picked for a shareable long image, in conversation order.
struct MessageSelection: Equatable {
    var sessionId: String
    var ids: Set<String>
}

/// Renders selected messages into one tall image (a "long screenshot") for sharing or saving to Photos.
/// The card is drawn with `ImageRenderer`; replies use the chat's own Markdown views in their still form
/// (`MarkdownImageExport`), so formulas, tables and highlighted code look as they do on screen.
@MainActor
enum ConversationImageExporter {
    enum ExportError: Error { case empty, renderFailed }

    static let cardWidth: CGFloat = 390
    static let cardPadding: CGFloat = 24

    static func render(
        session: Session, messages: [Message], locale: AppLocale, showModelInfo: Bool
    ) async throws -> UIImage {
        let items = messages.compactMap { SnapshotItem($0, locale: locale) }
        guard !items.isEmpty else { throw ExportError.empty }
        let title = session.title.isEmpty ? L10n.t("untitledChat", locale: locale) : session.title
        let colophon = SnapshotColophon(items: items, locale: locale, showModelInfo: showModelInfo)
        let export = MarkdownImageExport(contentWidth: cardWidth - cardPadding * 2)
        // Light and default text size whatever the phone is set to: the picture is for someone else.
        let card = ConversationSnapshotCard(title: title, items: items, colophon: colophon)
            .environment(\.markdownImageExport, export)
            .environment(\.locale, locale.foundationLocale)
            .environment(\.colorScheme, .light)
            .environment(\.dynamicTypeSize, .large)
            // Scaled font sizes are rounded to the display scale. Without one fixed value the measuring pass
            // would ask for formulas at 17 pt and the drawing pass would want them at 16.67 pt.
            .environment(\.displayScale, 3)

        func makeRenderer() -> ImageRenderer<some View> {
            let renderer = ImageRenderer(content: card)
            renderer.proposedSize = ProposedViewSize(width: cardWidth, height: nil)
            renderer.isOpaque = true
            return renderer
        }

        // A first layout pass only finds the formulas that still need pictures.
        makeRenderer().render { _, _ in }
        if !export.missingMath.isEmpty {
            await renderMath(export.missingMath)
            try Task.checkCancellation()
        }

        let renderer = makeRenderer()
        var height: CGFloat = 0
        renderer.render { size, _ in height = size.height }
        // 3x for normal lengths; very long selections drop to 2x to stay well inside image memory limits.
        renderer.scale = height > 6000 ? 2 : 3
        guard let image = renderer.uiImage else { throw ExportError.renderFailed }
        return image
    }

    private static func renderMath(_ keys: Set<MathRenderKey>) async {
        // Asked for together, so the web view lays them out in batches.
        await withTaskGroup(of: Void.self) { group in
            for key in keys {
                group.addTask { @MainActor in
                    _ = await MathSnapshotStore.shared.renderSnapshot(for: key)
                }
            }
        }
    }

    /// Writes the image into its own temporary folder, named after the conversation, so the share sheet
    /// shows a thumbnail and a readable name.
    static func writePNG(_ image: UIImage, title: String, locale: AppLocale) throws -> URL {
        guard let data = image.pngData() else { throw ExportError.renderFailed }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds-export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let filename = ConversationExportBuilder.sanitizedFilename(
            title: title,
            fallback: L10n.t("untitledChat", locale: locale),
            ext: "png"
        )
        let url = dir.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        return url
    }
}

/// The signature block at the foot of the image: which model(s) answered, how, and when.
@MainActor
struct SnapshotColophon {
    /// `nil` when hidden, or when no reply in the selection recorded its model (never guessed).
    var models: String?
    var detail: String

    init(items: [SnapshotItem], locale: AppLocale, showModelInfo: Bool) {
        var ids: [String] = []
        for id in items.compactMap(\.model) where !ids.contains(id) {
            ids.append(id)
        }
        if showModelInfo, !ids.isEmpty {
            // One model gets its full name; several share the line with their short names.
            let names = ids.count == 1
                ? [AppSettings.modelDisplayInfo(for: ids[0]).name]
                : ids.map { AppSettings.modelDisplayInfo(for: $0).shortName }
            models = names.joined(separator: locale == .zhCN ? "、" : ", ")
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy.MM.dd"
        // "Vitro" moves to this line when the model name takes the first one.
        var parts: [String] = models == nil ? [] : ["Vitro"]
        if showModelInfo, items.contains(where: \.thinking) {
            parts.append(L10n.t("thinkingSwitchShort", locale: locale))
        }
        parts.append(formatter.string(from: items.first?.date ?? Date()))
        parts.append(L10n.t("longImageFooterCaveat", locale: locale))
        detail = parts.joined(separator: " · ")
    }
}

struct SnapshotItem: Identifiable {
    enum Role { case user, assistant }
    var id: String
    var role: Role
    var text: String
    var fileNames: [String]
    var date: Date
    var model: String?
    var thinking = false

    init?(_ message: Message, locale: AppLocale) {
        switch message {
        case let .user(user):
            let text = user.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty || !user.files.isEmpty else { return nil }
            self.init(id: user.id, role: .user, text: text, fileNames: user.files.map(\.name), date: user.createdAt)
        case let .assistant(reply):
            let text = ReplyNotice.answerMarkdown(reply, locale: locale)
            guard !text.isEmpty else { return nil }
            self.init(id: reply.id, role: .assistant, text: text, fileNames: [], date: reply.createdAt)
            model = reply.model
            thinking = reply.thinking == true
        }
    }

    init(id: String, role: Role, text: String, fileNames: [String], date: Date) {
        self.id = id
        self.role = role
        self.text = text
        self.fileNames = fileNames
        self.date = date
    }
}

/// The shareable card: the title, the messages, and a signature block.
struct ConversationSnapshotCard: View {
    var title: String
    var items: [SnapshotItem]
    var colophon: SnapshotColophon

    var body: some View {
        WholePointHeight {
            content
        }
        .background(Color.white)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)

            ForEach(items) { item in
                switch item.role {
                case .user:
                    userBubble(item)
                case .assistant:
                    // No sources are passed, which leaves citation numbers out: in a picture they lead nowhere.
                    BlockListView(
                        blocks: MarkdownParseCache.blocks(for: item.text),
                        style: .body,
                        isStreaming: false,
                        sources: []
                    )
                }
            }

            footer
        }
        .padding(.horizontal, ConversationImageExporter.cardPadding)
        .padding(.top, 32)
        .padding(.bottom, 24)
        .frame(width: ConversationImageExporter.cardWidth, alignment: .leading)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle().fill(Color(hex: 0xE5E5EA)).frame(height: 0.5)
            HStack(spacing: 10) {
                VitroBrandMark(size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(colophon.models ?? "Vitro")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x1C1C1E))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(colophon.detail)
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0x8E8E93))
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.top, 8)
    }

    private func userBubble(_ item: SnapshotItem) -> some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                ForEach(item.fileNames, id: \.self) { name in
                    Label(name, systemImage: "paperclip")
                        .font(.system(size: 12))
                        .foregroundStyle(Color(hex: 0x6C6C70))
                        .lineLimit(1)
                }
                if !item.text.isEmpty {
                    Text(item.text)
                        .font(.system(size: MarkdownStyle.body.baseFontSize))
                        .foregroundStyle(Color.primaryText)
                        .lineSpacing(MarkdownStyle.body.lineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, DSSpacing.lg - 1)
            .padding(.vertical, DSSpacing.sm + 2)
            .background(Color.userBubble, in: RoundedRectangle(cornerRadius: DSRadius.bubble, style: .continuous))
        }
    }
}

/// Rounds the card up to whole points. A height ending part-way through a pixel leaves a black line along the
/// bottom of the opaque image.
private struct WholePointHeight: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews[0].sizeThatFits(proposal)
        return CGSize(width: size.width, height: size.height.rounded(.up))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(at: bounds.origin, proposal: proposal)
    }
}

// MARK: - Message menu items shared by user and assistant messages

@MainActor
enum MessageMenuItems {
    /// Quote, Share and "Select for Image" for one message.
    static func standard(
        sessionId: String,
        messageId: String,
        text: String,
        container: AppContainer,
        windowSession: WindowSessionController
    ) -> [MessageMenuItem] {
        var items: [MessageMenuItem] = []
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            items.append(MessageMenuItem(title: tr("quoteReply"), systemImage: "text.quote") {
                quote(trimmed, sessionId: sessionId, container: container, windowSession: windowSession)
            })
            items.append(MessageMenuItem(title: tr("share"), systemImage: "square.and.arrow.up") {
                presentShareSheet(items: [trimmed])
            })
        }
        items.append(MessageMenuItem(title: tr("selectForImage"), systemImage: "checkmark.circle") {
            // Also drops the text selection the menu came from, or its handles stay over the list.
            dismissKeyboard()
            windowSession.router.messageSelection = MessageSelection(sessionId: sessionId, ids: [messageId])
        })
        return items
    }

    /// Puts the message in the composer as a Markdown block quote, ahead of anything already typed.
    static func quote(_ text: String, sessionId: String, container: AppContainer, windowSession: WindowSessionController) {
        let excerpt = text.count > 600 ? String(text.prefix(600)) + "…" : text
        let quoted = excerpt
            .components(separatedBy: "\n")
            .map { "> " + $0 }
            .joined(separator: "\n")
        let key = windowSession.draftKey(for: sessionId)
        let existing = container.drafts.draft(for: key).text
        container.drafts.setText(quoted + "\n\n" + existing, for: key)
        windowSession.router.focusComposer()
    }

    static func presentShareSheet(items: [Any]) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
            let root = scene.keyWindow?.rootViewController else { return }
        var top = root
        while let presented = top.presentedViewController { top = presented }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }
}

// MARK: - Selection mode UI

/// In selection mode, puts a check circle beside each message and turns the row into one tap target.
struct MessageSelectModifier: ViewModifier {
    var sessionId: String
    var messageId: String

    @Environment(\.windowSession) private var windowSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let selection = windowSession.router.messageSelection
        let active = selection?.sessionId == sessionId
        let selected = active && (selection?.ids.contains(messageId) ?? false)
        HStack(alignment: .top, spacing: DSSpacing.md) {
            if active {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.brand : Color.tertiaryText)
                    .contentTransition(.symbolEffect(.replace))
                    .padding(.top, DSSpacing.xs)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            content
                // This row hands the message a fixed height, which its parts would then share out: next to a
                // quote's stretching bar, a code block got squeezed and lost its last lines.
                .fixedSize(horizontal: false, vertical: true)
                .allowsHitTesting(!active)
                .opacity(active && !selected ? 0.55 : 1)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard active else { return }
            toggle()
        }
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: active)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: selected)
        .sensoryFeedback(.selection, trigger: selected)
        .accessibilityAddTraits(active ? (selected ? [.isButton, .isSelected] : .isButton) : [])
    }

    private func toggle() {
        guard var selection = windowSession.router.messageSelection else { return }
        if selection.ids.contains(messageId) {
            selection.ids.remove(messageId)
        } else {
            selection.ids.insert(messageId)
        }
        windowSession.router.messageSelection = selection
    }
}

/// Replaces the composer while picking messages: Cancel, count, Select All, and Create Image.
struct MessageSelectionBar: View {
    var sessionId: String
    var allIds: [String]
    var onCreate: () -> Void

    @Environment(\.windowSession) private var windowSession

    var body: some View {
        let count = windowSession.router.messageSelection?.ids.count ?? 0
        let allSelected = count == allIds.count && count > 0
        HStack(spacing: DSSpacing.md) {
            Button(tr("cancel")) {
                windowSession.router.messageSelection = nil
            }
            .accessibilityIdentifier("selection.cancel")

            Spacer(minLength: 0)

            Button(tr(allSelected ? "deselectAll" : "selectAll")) {
                windowSession.router.messageSelection = MessageSelection(
                    sessionId: sessionId,
                    ids: allSelected ? [] : Set(allIds)
                )
            }

            Button {
                onCreate()
            } label: {
                Text(tr("createLongImage", ["count": String(count)]))
                    .font(DSFont.rowTitle.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(Color.brand)
            .disabled(count == 0)
            .accessibilityIdentifier("selection.createImage")
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.sm)
        .frame(minHeight: 56)
        .floatingGlass(in: RoundedRectangle(cornerRadius: DSRadius.composer, style: .continuous))
        .padding(.horizontal, DSSpacing.lg)
        .frame(maxWidth: DSLayout.readableWidth)
        .frame(maxWidth: .infinity)
    }
}
