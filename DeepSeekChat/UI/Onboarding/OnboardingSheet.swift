import SwiftUI
import UIKit

/// First-launch onboarding: a system form sheet that asks for an API key and which kind of service it is for.
/// "Later" is the neutral cancel button in the navigation bar; the one filled action, "Verify and start",
/// is pinned along the bottom edge, where it stays in reach with the keyboard up.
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
    @FocusState private var keyFieldFocused: Bool

    private var apiKeysURL: URL {
        switch container.settings.apiKind {
        case .deepSeek: URL(string: "https://platform.deepseek.com/api_keys")!
        case .anthropic: URL(string: "https://platform.claude.com/settings/keys")!
        case .openAI: URL(string: "https://platform.openai.com/api-keys")!
        }
    }

    init(container: AppContainer, windowSession: WindowSessionController) {
        self.container = container
        self.windowSession = windowSession
        _vm = State(initialValue: SettingsViewModel(container: container, toast: windowSession.toast))
    }

    private var trimmedDraft: String {
        vm.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        @Bindable var model = vm
        @Bindable var settings = container.settings

        NavigationStack {
            Form {
                Section {
                    VStack(spacing: DSSpacing.md) {
                        VitroBrandMark(size: 48)
                        Text(tr("onboardingTitle"))
                            .font(.title2.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text(tr("onboardingSubtitle"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }

                Section {
                    Picker(tr("apiKind"), selection: Binding(
                        get: { settings.apiKind },
                        set: { settings.setActiveKind($0); vm.keyError = nil }
                    )) {
                        ForEach(APIKind.allCases) { kind in
                            Text(kind == .openAI ? tr("apiKindOpenAI") : kind.displayName).tag(kind)
                        }
                    }
                    .accessibilityIdentifier("onboarding.apiKind")
                }

                Section {
                    HStack {
                        Group {
                            if vm.revealKey {
                                TextField(tr("apiKeyPlaceholder"), text: $model.apiKeyDraft)
                            } else {
                                SecureField(tr("apiKeyPlaceholder"), text: $model.apiKeyDraft)
                            }
                        }
                        .textContentType(.password)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.go)
                        .focused($keyFieldFocused)
                        .onSubmit { submit() }

                        Button {
                            vm.revealKey.toggle()
                        } label: {
                            Image(systemName: vm.revealKey ? "eye.slash" : "eye")
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(tr(vm.revealKey ? "hideAPIKey" : "showAPIKey"))
                    }

                    Button {
                        pasteKey()
                    } label: {
                        Label(tr("onboardingPasteKey"), systemImage: "doc.on.clipboard")
                    }
                } header: {
                    Text("API Key")
                } footer: {
                    status
                }

                // Someone starting out has no key yet, so where to get one comes before the advanced address.
                Section {
                    Link(destination: apiKeysURL) {
                        Label(tr("apiKeyGet"), systemImage: "arrow.up.right.square")
                    }
                }

                // Other address: a gateway, proxy or another service of the chosen kind. Collapsed by default; the key is
                // verified against whatever address is set here.
                Section {
                    DisclosureGroup(tr("onboardingCustomEndpoint")) {
                        TextField(settings.apiKind.defaultBaseURL, text: $settings.apiBaseURL)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .accessibilityIdentifier("onboarding.baseURLField")
                    }
                    .accessibilityIdentifier("onboarding.customEndpoint")
                } footer: {
                    Text(tr("apiBaseURLFooter"))
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .bottomActionBar { continueBar }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("onboardingLater")) {
                        container.settings.hasSeenOnboarding = true
                        dismiss()
                    }
                    // Neutral, so skipping doesn't look like the main action.
                    .tint(Color.primaryText)
                    .accessibilityIdentifier("onboarding.laterButton")
                }
            }
        }
        .overlay {
            ToastOverlay(isSheetContext: true)
                .environment(\.windowSession, windowSession)
        }
        .tint(Color.brand)
        .presentationDetents([.large])
        .presentationSizing(.form)
        .onDisappear {
            container.settings.hasSeenOnboarding = true
        }
    }

    /// The one filled button of the sheet. It never goes grey: a dimmed button was easy to overlook and gave a
    /// newcomer no hint what to do. Without a key, tapping it puts the cursor in the key field instead.
    private var continueBar: some View {
        Button {
            if trimmedDraft.isEmpty {
                keyFieldFocused = true
            } else {
                submit()
            }
        } label: {
            Group {
                if vm.verifyingKey {
                    ProgressView().tint(.white)
                } else {
                    Text(tr("onboardingContinue"))
                }
            }
            .font(DSFont.rowTitle.weight(.semibold))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .disabled(vm.verifyingKey)
        .accessibilityIdentifier("onboarding.continueButton")
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.sm)
    }

    /// Footer under the key field: verifying, error, or saved.
    @ViewBuilder
    private var status: some View {
        if vm.verifyingKey {
            Text(tr("apiKeyVerifying"))
        } else if let error = vm.keyError {
            Label(error, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.errorText)
        } else if container.settings.hasAPIKey {
            Label(tr("apiKeySaved"), systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.successText)
        }
    }

    /// Pastes whatever key is on the clipboard; the server decides whether it is valid (gateways and
    /// compatible services use other key formats than DeepSeek's `sk-`).
    private func pasteKey() {
        let pasted = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pasted.isEmpty, !pasted.contains(where: \.isNewline) else {
            vm.keyError = tr("onboardingClipboardEmpty")
            return
        }
        vm.apiKeyDraft = pasted
        vm.keyError = nil
    }

    private func submit() {
        guard !trimmedDraft.isEmpty, !vm.verifyingKey else { return }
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
