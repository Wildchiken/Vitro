import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Two-row composer card (design spec): attachments and an auto-growing text field on top,
/// then DeepThink / Search chips on the left and the `+` menu and mic/send/stop button on the right.
struct ChatInputBar: View {
    var sessionId: String?

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var rawButtonIconSize: CGFloat = 18
    @ScaledMetric(relativeTo: .body) private var rawControlCircleSize: CGFloat = 36
    @ScaledMetric(relativeTo: .body) private var rawControlRowHeight: CGFloat = 40
    @State private var voice = VoiceInputController()
    @State private var focused = false
    /// Bumped each time the bar leaves the screen; the text view is rebuilt for it.
    @State private var visit = 0
    @State private var sendTrigger = 0
    @State private var micTrigger = 0

    @State private var showPhotoPicker = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var showCamera = false

    private var buttonIconSize: CGFloat { min(26, max(18, rawButtonIconSize)) }
    private var controlCircleSize: CGFloat { min(46, max(36, rawControlCircleSize)) }
    /// Hit area for the in-card buttons: at least 44 pt, growing with the visible circle.
    private var controlHitSize: CGFloat { max(44, controlCircleSize + 4) }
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
                    PreservedDraftBar(keys: preservedDraftKeys) { focused = true }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                composerCard
            }
        }
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: thinkingEnabled)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: searchEnabled)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: draft.attachments.isEmpty)
        .animation(reduceMotion ? nil : DSMotion.quickSpring, value: preservedDraftKeys.count)
        .padding(.horizontal, DSSpacing.lg)
        .padding(.bottom, 0)
        .frame(maxWidth: DSLayout.readableWidth)
        .frame(maxWidth: .infinity)
        .disabled(store.importingHistory)
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems, maxSelectionCount: 10, matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await intake.addPhotos(items) }
        }
        .fileImporter(isPresented: $showFileImporter, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case let .success(urls) = result { intake.addFiles(urls) }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in
                Task {
                    if let file = await AttachmentProcessor.loadCameraImage(image) {
                        intake.add([file])
                    } else {
                        windowSession.toast.show(tr("fileReadFailed"), style: .error)
                    }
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
            takePendingFocus()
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
        .onDisappear {
            voice.cancel()
            // Leaving the chat drops focus and the text view itself: UIKit remembers a text view that had the
            // keyboard during a pop and would bring the keyboard up again with the next chat opened.
            focused = false
            visit += 1
        }
        .onChange(of: windowSession.router.composerFocusRequest) { _, _ in
            takePendingFocus()
        }
        .onChange(of: focused) { _, isFocused in
            if isFocused { windowSession.router.composerFocusPending = false }
        }
        .onChange(of: windowSession.router.voiceInputRequest) { _, _ in
            guard windowSession.router.ensureAPIKey(), voice.state == .idle else { return }
            container.windows.markFocused(windowSession)
            focused = false
            Task { await voice.start() }
        }
        .onDrop(of: [.item], isTargeted: nil) { providers in
            guard settings.hasAPIKey else { return false }
            Task { await intake.addDropped(providers) }
            return true
        }
    }

    // MARK: - Missing Key Guidance Bar

    /// Same two-row card as the composer so nothing jumps once a key is added: the prompt sits where the
    /// text goes, the action sits where the send button goes.
    private var missingKeyBar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(tr("apiKeyComposerPrompt"))
                .font(DSFont.body)
                .foregroundStyle(Color.secondaryText)
                .lineLimit(2)
                .padding(.horizontal, 16)
                .padding(.top, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Spacer(minLength: 0)
                Button(tr("addAPIKey")) {
                    container.windows.markFocused(windowSession)
                    windowSession.router.showOnboarding = true
                }
                .font(DSFont.rowTitle.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Color.brand)
                .frame(minHeight: controlHitSize)
                .accessibilityIdentifier("composer.configureKeyButton")
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .modifier(ComposerSurfaceModifier())
    }

    // MARK: - Capability Chips (always visible, like the toggles in mainstream chat apps)

    private var capabilityChips: some View {
        HStack(spacing: DSSpacing.xs) {
            if settings.apiKind.supportsThinking {
            CapabilityChip(title: tr("thinkingSwitchShort"), systemImage: "atom", isOn: thinkingEnabled) {
                withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                    thinkingBinding.wrappedValue.toggle()
                }
            }
            // Long-press: pick the thinking strength without leaving the chat.
            .contextMenu {
                Picker(tr("thinkingEffortTitle"), selection: Bindable(settings).thinkingEffort) {
                    ForEach(ThinkingEffort.allCases, id: \.self) { effort in
                        Text(effort.localizedName).tag(effort)
                    }
                }
            }
            .accessibilityHint(tr("thinkingEffortChipHint", ["effort": settings.thinkingEffort.localizedName]))
            .accessibilityIdentifier("composer.chip.thinking")
            }

            if settings.apiKind.supportsSearch {
            CapabilityChip(title: tr("searchShort"), systemImage: "globe", isOn: searchEnabled) {
                withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                    searchBinding.wrappedValue.toggle()
                }
            }
            .accessibilityIdentifier("composer.chip.search")
            }

        }
        .sensoryFeedback(.selection, trigger: thinkingEnabled)
        .sensoryFeedback(.selection, trigger: searchEnabled)
    }

    // MARK: - Two-Row Composer Card

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !draft.attachments.isEmpty {
                DraftAttachmentsRow(draftKey: draftKey, attachments: draft.attachments)
                    .padding(.leading, 12)
                    .padding(.top, 6)
            }
            inputArea
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DSSpacing.xs) {
                capabilityChips
                Spacer(minLength: 0)
                plusMenu
                trailingActionButton
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .padding(.bottom, 4)
        }
        .modifier(ComposerSurfaceModifier())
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
            // Always listed: a Menu builds its items once, so a clipboard check here goes stale as soon as the
            // user copies something in another app. The tap checks type metadata first (no paste prompt).
            Button {
                if windowSession.router.ensureAPIKey() {
                    Task { await intake.pasteFromClipboard() }
                }
            } label: {
                Label(tr("pasteFromClipboard"), systemImage: "doc.on.clipboard")
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: buttonIconSize * 0.85, weight: .medium))
        }
        .menuStyle(.button)
        // The composer card is already glass; controls inside it stay non-glass (no glass on glass).
        .buttonStyle(ComposerCircleButtonStyle(diameter: controlCircleSize))
        .frame(width: controlHitSize, height: controlHitSize)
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
                    .contentTransition(.numericText(value: Double(voice.elapsedSeconds)))
                    .animation(reduceMotion ? nil : DSMotion.indicatorSpring, value: voice.elapsedSeconds)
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
            ComposerTextView(
                text: text,
                isFocused: $focused,
                placeholder: tr("chatInputPlaceholderChat"),
                onSubmit: {
                    guard canSend && voice.state == .idle else { return false }
                    send()
                    return true
                },
                onPasteAttachments: { providers in
                    Task { await intake.addDropped(providers) }
                }
            )
            .frame(minHeight: controlRowHeight)
            .id(visit)
        }
    }

    private var trailingActionButton: some View {
        let mode = trailingMode
        let isDisabled: Bool = switch mode {
        case let .send(enabled): !enabled
        default: false
        }
        // Voice, send and recording are brand-filled; stop is an iridescent pearl; transcribing waits in a quiet fill.
        let fill: Color = switch mode {
        case .mic, .send, .voiceRecording: Color.brand
        case .stop: Color.clear
        case .voiceTranscribing: Color.subtleFill
        }
        let glyph: Color = switch mode {
        case .mic, .send, .voiceRecording: Color.white
        case .stop: Color.black.opacity(0.72)
        case .voiceTranscribing: Color.secondaryText
        }
        return Button {
            handleTrailingAction(mode)
        } label: {
            trailingActionLabel(for: mode)
        }
        .buttonStyle(ComposerCircleButtonStyle(diameter: controlCircleSize, fill: fill, glyph: glyph, pearl: mode == .stop))
        .frame(width: controlHitSize, height: controlHitSize)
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

        let iconFont: Font = switch mode {
        case .stop: .system(size: max(13, buttonIconSize * 0.62), weight: .bold)
        case .send: .system(size: max(15, buttonIconSize * 0.8), weight: .semibold)
        case .voiceTranscribing: .system(size: max(13, buttonIconSize * 0.62), weight: .semibold)
        case .voiceRecording, .mic: .system(size: buttonIconSize * 0.8, weight: .medium)
        }

        Image(systemName: symbolName)
            .font(iconFont)
            .frame(width: controlCircleSize, height: controlCircleSize)
            .contentTransition(.symbolEffect(.replace.downUp.byLayer))
            .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: mode == .voiceRecording)
            .symbolEffect(.bounce.up, value: sendTrigger)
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
            // Tapping Send means the user is done typing: drop the keyboard so the reply has the screen.
            // A hardware-keyboard Return (onSubmit) keeps focus for the next message.
            focused = false
            send()
        case .mic:
            container.windows.markFocused(windowSession)
            guard windowSession.router.ensureAPIKey() else { return }
            micTrigger += 1
            focused = false
            Task { await voice.start() }
        }
    }

    /// The request stays pending until focus really lands (see `onChange(of: focused)`). A composer that already
    /// has focus spends it at once: nothing would change to clear it, and the next chat opened would take it.
    private func takePendingFocus() {
        guard windowSession.router.composerFocusPending else { return }
        guard settings.hasAPIKey, !focused else {
            windowSession.router.composerFocusPending = false
            return
        }
        focused = true
    }

    private func bindVoiceCallback(for targetDraftKey: String) {
        voice.onAutoTranscript = { transcript in
            appendTranscript(transcript, for: targetDraftKey)
        }
    }

    private func appendTranscript(_ transcript: String, for targetDraftKey: String) {
        guard !transcript.isEmpty else { return }
        let current = drafts.draft(for: targetDraftKey).text
        drafts.setText(ReplyLogic.appendingDictation(transcript, to: current), for: targetDraftKey)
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

    private var intake: ComposerAttachmentIntake {
        ComposerAttachmentIntake(container: container, windowSession: windowSession, draftKey: draftKey)
    }
}

#if DEBUG
#Preview("ChatInputBar · Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    ZStack(alignment: .bottom) {
        Color.chatBackground.ignoresSafeArea()
        ChatInputBar(sessionId: nil)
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
        ChatInputBar(sessionId: nil)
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
        ChatInputBar(sessionId: nil)
            .padding(.bottom, DSSpacing.md)
    }
    .environment(\.appContainer, container)
    .environment(\.locale, AppLocale.zhCN.foundationLocale)
    .environment(\.dynamicTypeSize, .accessibility3)
    .preferredColorScheme(.light)
}
#endif
