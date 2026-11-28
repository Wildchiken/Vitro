import SwiftUI
import UIKit

/// First-launch onboarding sheet guiding new users to verify an API key in under 30 seconds.
struct OnboardingSheet: View {
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession

    var body: some View {
        OnboardingScreen(container: container, windowSession: windowSession)
    }
}

private struct OnboardingScreen: View {
    let container: AppContainer
    let windowSession: WindowSessionController
    @Environment(\.dismiss) private var dismiss
    @State private var vm: SettingsViewModel
    @State private var measuredContentHeight: CGFloat = 330
    @FocusState private var keyFieldFocused: Bool

    private var isPad: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }

    init(container: AppContainer, windowSession: WindowSessionController) {
        self.container = container
        self.windowSession = windowSession
        _vm = State(initialValue: SettingsViewModel(container: container, toast: windowSession.toast))
    }

    var body: some View {
        let compactHeight = min(660, max(320, measuredContentHeight + 52))

        Group {
            if isPad {
                VStack(spacing: 0) {
                    HStack {
                        laterButton
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        Spacer()
                    }
                    .padding(.horizontal, DSSpacing.xl)
                    .padding(.top, DSSpacing.md)
                    .padding(.bottom, DSSpacing.xxs)

                    ViewThatFits(in: .vertical) {
                        onboardingContent(vm)
                        ScrollView {
                            onboardingContent(vm)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                .frame(width: 460)
                .background(Color.chatBackground)
            } else {
                NavigationStack {
                    ScrollView {
                        onboardingContent(vm)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                                if newHeight > 80 && abs(measuredContentHeight - newHeight) > 1 {
                                    measuredContentHeight = newHeight
                                }
                            }
                    }
                    .background(Color.chatBackground.ignoresSafeArea())
                    .scrollBounceBehavior(.basedOnSize)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        laterToolbarItem
                    }
                }
            }
        }
        .overlay {
            ToastOverlay(isSheetContext: true)
                .environment(\.windowSession, windowSession)
        }
        .tint(Color.brand)
        .modifier(OnboardingPresentationModifier(isPad: isPad, compactHeight: compactHeight))
        .presentationBackground(Color.chatBackground)
        .onDisappear {
            container.settings.hasSeenOnboarding = true
        }
    }

    @ToolbarContentBuilder
    private var laterToolbarItem: some ToolbarContent {
        if #available(iOS 26.0, *) {
            ToolbarItem(placement: .cancellationAction) {
                laterButton
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .cancellationAction) {
                laterButton
            }
        }
    }

    private var laterButton: some View {
        Button(tr("onboardingLater")) {
            container.settings.hasSeenOnboarding = true
            dismiss()
        }
        .foregroundStyle(Color.secondaryText)
        .accessibilityIdentifier("onboarding.laterButton")
    }

    @ViewBuilder
    private func onboardingContent(_ vm: SettingsViewModel) -> some View {
        @Bindable var model = vm
        let trimmedDraft = vm.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(spacing: DSSpacing.xl) {
            VStack(spacing: DSSpacing.md) {
                VitroBrandMark(size: 44)

                Text(tr("onboardingTitle"))
                    .font(DSFont.title)
                    .tracking(-0.4)
                    .foregroundStyle(Color.primaryText)
                    .multilineTextAlignment(.center)

                Text(tr("onboardingSubtitle"))
                    .font(DSFont.rowTitle)
                    .foregroundStyle(Color.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, DSSpacing.xs)

            VStack(alignment: .leading, spacing: DSSpacing.sm) {
                HStack(spacing: DSSpacing.xs) {
                    Group {
                        if vm.revealKey {
                            TextField(tr("apiKeyPlaceholder"), text: $model.apiKeyDraft)
                        } else {
                            SecureField(tr("apiKeyPlaceholder"), text: $model.apiKeyDraft)
                        }
                    }
                    .font(DSFont.body)
                    .foregroundStyle(Color.primaryText)
                    .textContentType(.password)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.go)
                    .focused($keyFieldFocused)
                    .onSubmit {
                        submit(vm)
                    }

                    Button {
                        vm.revealKey.toggle()
                    } label: {
                        Image(systemName: vm.revealKey ? "eye.slash" : "eye")
                            .font(DSFont.rowTitle)
                            .foregroundStyle(Color.secondaryText)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(tr(vm.revealKey ? "hideAPIKey" : "showAPIKey"))
                }
                .padding(.leading, DSSpacing.md)
                .padding(.trailing, DSSpacing.xs)
                .padding(.vertical, DSSpacing.xxs)
                .elevatedSurface(in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))

                inlineStatus(vm)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DSSpacing.md) {
                        pasteKeyButton(vm)
                        Spacer(minLength: DSSpacing.sm)
                        getKeyLink
                    }
                    VStack(alignment: .leading, spacing: DSSpacing.xs) {
                        pasteKeyButton(vm)
                        getKeyLink
                    }
                }
            }

            Button {
                submit(vm)
            } label: {
                Text(tr("onboardingContinue"))
                    .font(DSFont.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.brand)
            .controlSize(.large)
            .disabled(trimmedDraft.isEmpty || vm.verifyingKey)
        }
        .frame(maxWidth: DSLayout.readableWidth)
        .padding(.horizontal, DSSpacing.xl)
        .padding(.bottom, DSSpacing.xl)
    }

    @ViewBuilder
    private func inlineStatus(_ vm: SettingsViewModel) -> some View {
        if vm.verifyingKey {
            HStack(spacing: DSSpacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Text(tr("apiKeyVerifying"))
                    .font(DSFont.meta)
                    .foregroundStyle(Color.secondaryText)
            }
            .padding(.top, DSSpacing.xxs)
        } else if let error = vm.keyError {
            Label {
                Text(error)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
            }
            .font(DSFont.meta)
            .foregroundStyle(Color.errorText)
            .padding(.top, DSSpacing.xxs)
        } else if container.settings.hasAPIKey {
            Label(tr("apiKeySaved"), systemImage: "checkmark.circle.fill")
                .font(DSFont.meta)
                .foregroundStyle(Color.successText)
                .padding(.top, DSSpacing.xxs)
        }
    }

    private func pasteKeyButton(_ vm: SettingsViewModel) -> some View {
        Button {
            let pasted = (UIPasteboard.general.string ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if pasted.hasPrefix("sk-") {
                vm.apiKeyDraft = pasted
                vm.keyError = nil
            } else {
                vm.keyError = tr("apiKeyInvalid")
            }
        } label: {
            Label(tr("onboardingPasteKey"), systemImage: "doc.on.clipboard")
                .font(DSFont.meta.weight(.medium))
                .foregroundStyle(Color.brandText)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
    }

    private var getKeyLink: some View {
        Link(destination: URL(string: "https://platform.deepseek.com/api_keys")!) {
            HStack(spacing: DSSpacing.xxs) {
                Text(tr("apiKeyGet"))
                Image(systemName: "arrow.up.right")
                    .font(DSFont.caption.weight(.semibold))
            }
            .font(DSFont.meta.weight(.medium))
            .foregroundStyle(Color.brandText)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .hoverEffect(.highlight)
    }

    private func submit(_ vm: SettingsViewModel) {
        let trimmed = vm.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !vm.verifyingKey else { return }
        keyFieldFocused = false
        Task {
            await vm.submitAPIKey()
            if container.settings.hasAPIKey {
                container.settings.hasSeenOnboarding = true
                dismiss()
                windowSession.router.focusComposer()
            }
        }
    }
}

private struct OnboardingPresentationModifier: ViewModifier {
    var isPad: Bool
    var compactHeight: CGFloat

    func body(content: Content) -> some View {
        if isPad {
            content
                .presentationSizing(.fitted)
        } else {
            content
                .presentationDetents([.height(compactHeight), .large])
                .presentationDragIndicator(.visible)
        }
    }
}

#if DEBUG
#Preview("Onboarding · Light ZH") {
    let container = AppContainer.preview(hasAPIKey: false, locale: .zhCN, theme: .light)
    OnboardingSheet()
        .environment(\.appContainer, container)
        .environment(\.windowSession, WindowSessionController())
        .environment(\.locale, AppLocale.zhCN.foundationLocale)
        .preferredColorScheme(.light)
}

#Preview("Onboarding · Dark EN AX3") {
    let container = AppContainer.preview(hasAPIKey: false, locale: .enUS, theme: .dark)
    OnboardingSheet()
        .environment(\.appContainer, container)
        .environment(\.windowSession, WindowSessionController())
        .environment(\.locale, AppLocale.enUS.foundationLocale)
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.dark)
}
#endif
