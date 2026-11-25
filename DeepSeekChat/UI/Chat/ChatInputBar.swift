import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Single-row iMessage-style floating glass capsule composer:
/// leading `+` menu (attachments + DeepThink/Search toggles), auto-growing input field,
/// active capability tags above only when enabled, and a trailing 3-state morphing mic/send/stop action.
struct ChatInputBar: View {
    var sessionId: String?
    var isCenteredWelcome = false

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var rawButtonIconSize: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var rawControlCircleSize: CGFloat = 34
    @ScaledMetric(relativeTo: .body) private var rawControlRowHeight: CGFloat = 40
    @State private var voice = VoiceInputController()
    @FocusState private var focused: Bool
    @State private var sendTrigger = 0
    @State private var micTrigger = 0

    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var showCamera = false

    private var buttonIconSize: CGFloat { min(26, max(18, rawButtonIconSize)) }
    private var controlCircleSize: CGFloat { min(46, max(34, rawControlCircleSize)) }
    private var controlRowHeight: CGFloat { min(52, max(40, rawControlRowHeight)) }

    private enum TrailingActionMode: Equatable {
        case stop
        case voiceRecording
        case voiceTranscribing
        case send(enabled: Bool)
        case mic
    }

    private var drafts: DraftStore { container.drafts }
    private var store: ChatStore { container.chatStore }
    private var settings: AppSettings { container.settings }
    private var uploads: UploadManager { container.uploads }
    private var draftKey: String { windowSession.draftKey(for: sessionId) }
    private var draft: Draft { drafts.draft(for: draftKey) }
    private var preservedDraftKeys: [String] {
        guard sessionId == nil else { return [] }
        return windowSession.preservedNewChatDraftKeys(using: drafts)
    }
    private var streaming: Bool { store.isStreaming(sessionId) }

    private var canSend: Bool {
        // Reading `uploads.tasks` keeps the send button synchronized with upload state.
        _ = uploads.tasks.count
        return settings.hasAPIKey && !streaming && !store.importingHistory && drafts.prepare(draftKey) != nil
    }

    private var trailingMode: TrailingActionMode {
        if streaming { return .stop }
        switch voice.state {
        case .recording: return .voiceRecording
        case .transcribing: return .voiceTranscribing
        case .idle:
            let hasContent = !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.attachments.isEmpty
            return hasContent ? .send(enabled: canSend) : .mic
        }
    }

    private var thinkingEnabled: Bool {
        store.resolvedThinking(for: sessionId)
    }

    private var searchEnabled: Bool {
        store.resolvedSearch(for: sessionId)
    }

    private var thinkingBinding: Binding<Bool> {
        Binding(
            get: { store.resolvedThinking(for: sessionId) },
            set: { newValue in
                if let sessionId {
                    store.setSessionThinking(sessionId, enabled: newValue)
                } else {
                    settings.thinking = newValue
                }
            }
        )
    }

    private var searchBinding: Binding<Bool> {
        Binding(
            get: { store.resolvedSearch(for: sessionId) },
            set: { newValue in
                if let sessionId {
                    store.setSessionSearch(sessionId, enabled: newValue)
                } else {
                    settings.search = newValue
                }
            }
        )
    }

    private var text: Binding<String> {
        Binding(
            get: { drafts.draft(for: draftKey).text },
            set: { drafts.setText($0, for: draftKey) }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            if !settings.hasAPIKey {
                missingKeyBar
            } else {
                if !preservedDraftKeys.isEmpty {
                    preservedDraftBar
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if !draft.attachments.isEmpty {
                    DraftAttachmentsRow(draftKey: draftKey, attachments: draft.attachments)
                }
                if thinkingEnabled || searchEnabled {
                    activeCapabilityTags
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                singleRowCapsule
            }
        }
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: thinkingEnabled)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: searchEnabled)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: draft.attachments.isEmpty)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: preservedDraftKeys.count)
        .padding(.horizontal, isCenteredWelcome ? 0 : DSSpacing.lg)
        .padding(.bottom, 0)
        .frame(maxWidth: DSLayout.readableWidth)
        .frame(maxWidth: .infinity)
        .disabled(store.importingHistory)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await addPhotos(items) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { addFiles(urls) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                if let data = image.jpegData(compressionQuality: 0.85) {
                    add([PendingFile(name: "IMG_\(AttachmentProcessor.timestamp()).jpg", data: data, mimeType: "image/jpeg")])
                }
            }
            .ignoresSafeArea()
        }
        .onChange(of: voice.error) { _, error in
            if let error { windowSession.toast.show(error, style: .error); voice.error = nil }
        }
        .onChange(of: voice.notice) { _, notice in
            if let notice { windowSession.toast.show(notice); voice.notice = nil }
        }
        .onAppear {
            voice.configure(client: container.client, settings: container.settings, readAloud: container.readAloud)
            bindVoiceCallback(for: draftKey)
            if settings.hasAPIKey {
                drafts.resumeUploadsIfNeeded(for: draftKey)
            }
        }
        .onChange(of: draftKey) { oldKey, newKey in
            if oldKey != newKey {
                if voice.state != .idle { voice.cancel() }
                bindVoiceCallback(for: newKey)
                if settings.hasAPIKey {
                    drafts.resumeUploadsIfNeeded(for: newKey)
                }
            }
        }
        .onDisappear { voice.cancel() }
        .onChange(of: windowSession.router.composerFocusRequest) { _, _ in
            guard settings.hasAPIKey else { return }
            focused = true
        }
        .onChange(of: windowSession.router.voiceInputRequest) { _, _ in
            guard windowSession.router.ensureAPIKey(), voice.state == .idle else { return }
            container.windows.markFocused(windowSession)
            focused = false
            Task { await voice.start() }
        }
        .onDrop(of: [.item], isTargeted: nil) { providers in
            guard settings.hasAPIKey else { return false }
            Task { await addDropped(providers) }
            return true
        }
    }

    // MARK: - Missing Key Guidance Bar

    private var missingKeyBar: some View {
        HStack(spacing: DSSpacing.sm) {
            Image(systemName: "key.fill")
                .font(DSFont.rowTitle)
                .foregroundStyle(Color.brandText)
                .accessibilityHidden(true)
            Text(tr("apiKeyComposerPrompt"))
                .font(DSFont.rowTitle)
                .foregroundStyle(Color.primaryText)
                .lineLimit(2)
            Spacer(minLength: DSSpacing.xs)
            Button(tr("configureAPIKey")) {
                container.windows.markFocused(windowSession)
                windowSession.router.showOnboarding = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .tint(Color.brand)
            .accessibilityIdentifier("composer.configureKeyButton")
        }
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, DSSpacing.sm)
        .frame(minHeight: 46)
        .modifier(ComposerSurfaceModifier(isCenteredWelcome: isCenteredWelcome, isFocused: false))
    }

    // MARK: - Preserved New-Chat Draft Switcher

    @ViewBuilder
    private var preservedDraftBar: some View {
        let keys = preservedDraftKeys
        if keys.count == 1, let singleKey = keys.first {
            Button {
                withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                    _ = windowSession.switchToPreservedNewChatDraft(using: drafts)
                }
                focused = true
            } label: {
                preservedDraftPillLabel(
                    title: tr("restorePreviousDraft"),
                    snippet: draftSnippet(for: singleKey)
                )
            }
            .buttonStyle(TactileScaleButtonStyle(scale: 0.97))
            .accessibilityIdentifier("composer.restoreDraftButton")
        } else if keys.count > 1 {
            Menu {
                ForEach(Array(keys.enumerated().reversed()), id: \.element) { index, key in
                    Button {
                        withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                            _ = windowSession.switchToPreservedNewChatDraft(at: index, using: drafts)
                        }
                        focused = true
                    } label: {
                        Text(draftSnippet(for: key))
                    }
                }
            } label: {
                preservedDraftPillLabel(
                    title: tr("savedDraftsCount", ["count": String(keys.count)]),
                    snippet: draftSnippet(for: keys.last ?? "")
                )
            }
            .tint(nil)
            .accessibilityIdentifier("composer.restoreDraftButton")
        }
    }

    private func preservedDraftPillLabel(title: String, snippet: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.uturn.backward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.brandText)
            Text(title)
                .font(DSFont.caption.weight(.semibold))
                .foregroundStyle(Color.brandText)
                .lineLimit(1)
            if !snippet.isEmpty {
                Text("· \(snippet)")
                    .font(DSFont.caption)
                    .foregroundStyle(Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 30)
        .background(Color.elevatedFill, in: Capsule())
        .overlay(Capsule().stroke(Color.hairline, lineWidth: 0.75))
    }

    private func draftSnippet(for key: String) -> String {
        let saved = drafts.draft(for: key)
        let trimmed = saved.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        if !trimmed.isEmpty {
            return String(trimmed.prefix(32))
        }
        if !saved.attachments.isEmpty {
            return tr("savedDraftAttachmentsOnly", ["count": String(saved.attachments.count)])
        }
        return ""
    }

    // MARK: - Active Capability Tags (Shown Only When Enabled)

    @ViewBuilder
    private var activeCapabilityTags: some View {
        HStack(spacing: DSSpacing.xs) {
            if thinkingEnabled {
                ActiveCapabilityTag(title: tr("thinkingSwitchShort"), icon: .think) {
                    withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                        thinkingBinding.wrappedValue = false
                    }
                }
                .accessibilityIdentifier("composer.tag.thinking")
            }
            if searchEnabled {
                ActiveCapabilityTag(title: tr("searchShort"), icon: .globe) {
                    withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                        searchBinding.wrappedValue = false
                    }
                }
                .accessibilityIdentifier("composer.tag.search")
            }
        }
        .sensoryFeedback(.selection, trigger: thinkingEnabled)
        .sensoryFeedback(.selection, trigger: searchEnabled)
    }

    // MARK: - Single-Row Capsule Composer

    private var singleRowCapsule: some View {
        HStack(alignment: .bottom, spacing: DSSpacing.xs) {
            plusMenu
            inputArea
                .frame(maxWidth: .infinity, alignment: .leading)
            trailingActionButton
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .modifier(ComposerSurfaceModifier(isCenteredWelcome: isCenteredWelcome, isFocused: focused))
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: focused)
    }

    private var plusMenu: some View {
        Menu {
            Button {
                if windowSession.router.ensureAPIKey() { showPhotoPicker = true }
            } label: {
                Label(tr("attachPhoto"), systemImage: "photo.on.rectangle")
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    if windowSession.router.ensureAPIKey() { showCamera = true }
                } label: {
                    Label(tr("attachCamera"), systemImage: "camera")
                }
            }
            Button {
                if windowSession.router.ensureAPIKey() { showFileImporter = true }
            } label: {
                Label(tr("attachFile"), systemImage: "folder")
            }
            if UIPasteboard.general.hasImages || UIPasteboard.general.hasURLs {
                Button {
                    if windowSession.router.ensureAPIKey() {
                        Task { await pasteFromClipboard() }
                    }
                } label: {
                    Label(tr("pasteFromClipboard"), systemImage: "doc.on.clipboard")
                }
            }
            Divider()
            Toggle(isOn: thinkingBinding) {
                Label(tr("thinkingSwitchShort"), systemImage: "sparkles")
            }
            Toggle(isOn: searchBinding) {
                Label(tr("searchShort"), systemImage: "globe")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: buttonIconSize, weight: .medium))
                .foregroundStyle(voice.state == .idle ? Color.primaryText : Color.tertiaryText)
                .frame(minWidth: max(44, controlCircleSize + 8), minHeight: controlRowHeight)
                .contentShape(Circle())
        }
        .tint(nil)
        .hoverEffect(.highlight)
        .disabled(voice.state != .idle)
        .accessibilityLabel(tr("composerMoreOptions"))
        .accessibilityIdentifier("composer.plusMenu")
    }

    @ViewBuilder
    private var inputArea: some View {
        switch voice.state {
        case .recording:
            HStack(spacing: 10) {
                Button {
                    voice.cancel()
                } label: {
                    DSIconView(icon: .closeSmall, size: 13)
                        .foregroundStyle(Color.secondaryText)
                        .frame(width: 28, height: 28)
                        .background(Color.subtleFill, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("voiceInputCancel"))

                VoiceSpectrumView(levels: voice.levels)
                    .frame(height: 28)

                Text(tr("voiceInputTimer", ["seconds": String(voice.elapsedSeconds)]))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(Color.secondaryText)
                    .fixedSize()
            }
            .frame(minHeight: 40)
        case .transcribing:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(tr("transcribing"))
                    .font(.subheadline)
                    .foregroundStyle(Color.secondaryText)
                Spacer()
            }
            .frame(minHeight: 40)
        case .idle:
            TextField(tr("chatInputPlaceholderChat"), text: text, axis: .vertical)
                .lineLimit(1...6)
                .font(DSFont.body)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                .foregroundStyle(Color.primaryText)
                .tint(Color.brand)
                .focused($focused)
                .accessibilityIdentifier("composer.textField")
                .padding(.vertical, 8)
                .frame(minHeight: controlRowHeight)
                .submitLabel(.return)
                .onKeyPress(.return, phases: .down) { press in
                    if press.modifiers.contains(.shift) { return .ignored }
                    guard press.modifiers.isEmpty || press.modifiers.contains(.command) else { return .ignored }
                    guard canSend && voice.state == .idle else { return .ignored }
                    send()
                    return .handled
                }
        }
    }

    private var trailingActionButton: some View {
        let mode = trailingMode
        let isDisabled: Bool = switch mode {
        case let .send(enabled): !enabled
        default: false
        }
        return Button {
            handleTrailingAction(mode)
        } label: {
            trailingActionLabel(for: mode)
                .frame(minWidth: max(44, controlCircleSize + 8), minHeight: controlRowHeight)
                .contentShape(Circle())
        }
        .buttonStyle(TactileScaleButtonStyle(scale: 0.92))
        .hoverEffect(.highlight)
        .disabled(isDisabled)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: mode)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.8), trigger: sendTrigger)
        .sensoryFeedback(.selection, trigger: micTrigger)
        .keyboardShortcut(mode == .send(enabled: true) ? KeyboardShortcut(.return, modifiers: .command) : nil)
        .accessibilityLabel(trailingAccessibilityLabel(for: mode))
        .accessibilityIdentifier("composer.trailingActionButton")
    }

    @ViewBuilder
    private func trailingActionLabel(for mode: TrailingActionMode) -> some View {
        let symbolName: String = switch mode {
        case .stop: "stop.fill"
        case .voiceRecording: "waveform"
        case .voiceTranscribing: "xmark"
        case .send: "arrow.up"
        case .mic: "mic"
        }

        let circleFill: Color = switch mode {
        case .stop: Color.primaryText
        case .voiceRecording: Color.brand
        case .voiceTranscribing: Color.subtleFill
        case let .send(enabled): enabled ? Color.brand : Color.subtleFill
        case .mic: Color.clear
        }

        let iconColor: Color = switch mode {
        case .stop: Color.chatBackground
        case .voiceRecording: Color.white
        case .voiceTranscribing: Color.secondaryText
        case let .send(enabled): enabled ? Color.white : Color.tertiaryText
        case .mic: Color.primaryText
        }

        let iconFont: Font = switch mode {
        case .stop: .system(size: max(13, buttonIconSize * 0.72), weight: .bold)
        case .send: .system(size: max(16, buttonIconSize * 0.92), weight: .semibold)
        case .voiceTranscribing: .system(size: max(13, buttonIconSize * 0.72), weight: .semibold)
        case .voiceRecording, .mic: .system(size: buttonIconSize, weight: .medium)
        }

        ZStack {
            Circle()
                .fill(circleFill)
                .frame(width: controlCircleSize, height: controlCircleSize)
            Image(systemName: symbolName)
                .font(iconFont)
                .foregroundStyle(iconColor)
                .contentTransition(.symbolEffect(.replace.downUp.byLayer))
                .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: mode == .voiceRecording)
                .symbolEffect(.bounce.up, value: sendTrigger)
        }
    }

    private func trailingAccessibilityLabel(for mode: TrailingActionMode) -> String {
        switch mode {
        case .stop: tr("chatInputStopButtonTooltip")
        case .voiceRecording: tr("voiceInputStop")
        case .voiceTranscribing: tr("voiceInputCancel")
        case .send: tr("send")
        case .mic: tr("voiceInput")
        }
    }

    private func handleTrailingAction(_ mode: TrailingActionMode) {
        switch mode {
        case .stop:
            if let sessionId { store.stop(sessionId) }
        case .voiceRecording:
            micTrigger += 1
            Task {
                if let transcript = await voice.stopAndTranscribe() {
                    appendTranscript(transcript, for: draftKey)
                }
            }
        case .voiceTranscribing:
            micTrigger += 1
            voice.cancel()
        case .send:
            send()
        case .mic:
            container.windows.markFocused(windowSession)
            guard windowSession.router.ensureAPIKey() else { return }
            micTrigger += 1
            focused = false
            Task { await voice.start() }
        }
    }

    private func bindVoiceCallback(for targetDraftKey: String) {
        voice.onAutoTranscript = { transcript in
            appendTranscript(transcript, for: targetDraftKey)
        }
    }

    private func appendTranscript(_ transcript: String, for targetDraftKey: String) {
        guard !transcript.isEmpty else { return }
        let current = drafts.draft(for: targetDraftKey).text
        drafts.setText(current.isEmpty ? transcript : current + transcript, for: targetDraftKey)
    }

    private func send() {
        container.windows.markFocused(windowSession)
        guard windowSession.router.ensureAPIKey() else { return }
        let currentDraftKey = draftKey
        let wasNewChat = (sessionId == nil)
        if let targetId = store.sendReturningSessionId(from: sessionId, draftKey: currentDraftKey, makeActive: false) {
            if wasNewChat {
                windowSession.handleNewChatDraftSent(using: drafts)
            }
            if windowSession.activeSessionId != targetId {
                windowSession.activeSessionId = targetId
            }
            sendTrigger += 1
        }
    }

    // MARK: Adding files

    private func add(_ files: [PendingFile]) {
        guard !files.isEmpty, windowSession.router.ensureAPIKey() else { return }
        if let error = drafts.addFiles(files, to: draftKey) {
            windowSession.toast.show(error, style: .error)
        }
    }

    /// Photos: keep PNG/JPEG/GIF/WebP as-is; convert HEIC and others to JPEG (HEIC isn't accepted by the API).
    private func addPhotos(_ items: [PhotosPickerItem]) async {
        let (files, hadFailure) = await AttachmentProcessor.loadPhotos(items)
        if hadFailure {
            windowSession.toast.show(tr("fileReadFailed"), style: .error)
        }
        add(files)
    }

    private func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            let (files, hadFailure) = await AttachmentProcessor.loadFiles(urls)
            if hadFailure {
                windowSession.toast.show(tr("fileReadFailed"), style: .error)
            }
            add(files)
        }
    }

    /// Drag & drop (iPad / multitasking), like the web drag mask.
    private func addDropped(_ providers: [NSItemProvider]) async {
        let (files, hadFailure) = await AttachmentProcessor.loadDropped(providers)
        if hadFailure {
            windowSession.toast.show(tr("fileReadFailed"), style: .error)
        }
        add(files)
    }

    private func pasteFromClipboard() async {
        let providers = UIPasteboard.general.itemProviders
        if !providers.isEmpty {
            let (files, hadFailure) = await AttachmentProcessor.loadDropped(providers)
            if !files.isEmpty {
                add(files)
                return
            }
            if hadFailure && !UIPasteboard.general.hasImages {
                windowSession.toast.show(tr("fileReadFailed"), style: .error)
                return
            }
        }
        let images = UIPasteboard.general.images ?? []
        if !images.isEmpty {
            let files: [PendingFile] = images.enumerated().compactMap { index, image in
                let hasAlpha: Bool = {
                    guard let alpha = image.cgImage?.alphaInfo else { return false }
                    switch alpha {
                    case .first, .last, .premultipliedFirst, .premultipliedLast, .alphaOnly: return true
                    default: return false
                    }
                }()
                if hasAlpha, let png = image.pngData() {
                    return PendingFile(
                        name: "PASTE_\(AttachmentProcessor.timestamp())_\(index + 1).png",
                        data: png,
                        mimeType: "image/png",
                        thumbnail: image
                    )
                }
                guard let data = image.jpegData(compressionQuality: 0.88) else { return nil }
                return PendingFile(
                    name: "PASTE_\(AttachmentProcessor.timestamp())_\(index + 1).jpg",
                    data: data,
                    mimeType: "image/jpeg",
                    thumbnail: image
                )
            }
            if files.isEmpty {
                windowSession.toast.show(tr("fileReadFailed"), style: .error)
            } else {
                add(files)
            }
        }
    }
}

// MARK: - Composer Surface & Active Tags

private struct ComposerSurfaceModifier: ViewModifier {
    var isCenteredWelcome: Bool
    var isFocused: Bool

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        if isCenteredWelcome {
            content
                .elevatedSurface(in: shape)
                .overlay(shape.stroke(isFocused ? Color.brand.opacity(0.35) : Color.clear, lineWidth: 1))
        } else if !reduceTransparency, #available(iOS 26, *) {
            content
                .floatingGlass(in: shape, tint: isFocused ? Color.brand.opacity(0.05) : nil)
        } else {
            content
                .floatingGlass(in: shape)
                .overlay(shape.stroke(isFocused ? Color.brand.opacity(0.35) : Color.clear, lineWidth: 1))
        }
    }
}

/// Compact dismissible capability pill displayed cleanly above the composer only when toggled on.
private struct ActiveCapabilityTag: View {
    var title: String
    var icon: DSIcon
    var onDismiss: () -> Void

    var body: some View {
        Button(action: onDismiss) {
            HStack(spacing: 4) {
                DSIconView(icon: icon, relativeTo: .caption2, size: 11, weight: .semibold)
                Text(title)
                    .font(DSFont.caption.weight(.medium))
                    .lineLimit(1)
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
            }
            .foregroundStyle(Color.brandText)
            .padding(.horizontal, 10)
            .frame(minHeight: 28)
            .background(Color.toggleOnFill, in: Capsule())
            .overlay(Capsule().stroke(Color.toggleOnBorder, lineWidth: 0.75))
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(TactileScaleButtonStyle(scale: 0.96))
        .hoverEffect(.highlight)
        .padding(.vertical, -8)
        .accessibilityLabel(tr("disableCapability", ["name": title]))
    }
}

/// UIImagePickerController wrapper for taking a photo.
struct CameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

#if DEBUG
#Preview("ChatInputBar · Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    ZStack(alignment: .bottom) {
        Color.chatBackground.ignoresSafeArea()
        ChatInputBar(sessionId: nil, isCenteredWelcome: false)
            .padding(.bottom, DSSpacing.md)
    }
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .preferredColorScheme(.light)
}

#Preview("ChatInputBar · Dark EN + Draft") {
    let container: AppContainer = {
        let c = AppContainer.preview(locale: .enUS, theme: .dark)
        c.drafts.setText("Review this actor cache implementation", for: nil)
        _ = c.drafts.addFiles(PreviewFixtures.samplePendingFiles, to: nil)
        return c
    }()
    ZStack(alignment: .bottom) {
        Color.chatBackground.ignoresSafeArea()
        ChatInputBar(sessionId: nil, isCenteredWelcome: false)
            .padding(.bottom, DSSpacing.md)
    }
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.enUS.foundationLocale)
    .preferredColorScheme(.dark)
}

#Preview("ChatInputBar · No Key AX3") {
    let container = AppContainer.preview(hasAPIKey: false, locale: .zhCN, theme: .light)
    ZStack(alignment: .bottom) {
        Color.chatBackground.ignoresSafeArea()
        ChatInputBar(sessionId: nil, isCenteredWelcome: false)
            .padding(.bottom, DSSpacing.md)
    }
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .environment(\.dynamicTypeSize, .accessibility3)
    .preferredColorScheme(.light)
}

#Preview("ChatInputBar · Centered Welcome") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    ZStack {
        Color.chatBackground.ignoresSafeArea()
        ChatInputBar(sessionId: nil, isCenteredWelcome: true)
            .padding(DSSpacing.lg)
    }
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .preferredColorScheme(.light)
}
#endif
