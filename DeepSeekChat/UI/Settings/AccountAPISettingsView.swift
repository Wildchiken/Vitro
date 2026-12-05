import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AccountAPISettingsDetailView: View {
    let container: AppContainer
    @Bindable var viewModel: SettingsViewModel
    @Binding var showRemoveKeyConfirm: Bool
    @State private var editingKey = false

    private static let apiKeysURL = URL(string: "https://platform.deepseek.com/api_keys")!

    private func speechModelField(_ title: String, placeholder: String, value: String?,
                                  save: @escaping (String) -> Void) -> some View {
        LabeledContent(title) {
            TextField(placeholder, text: Binding(get: { value ?? "" }, set: save))
                .multilineTextAlignment(.trailing)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    var body: some View {
        @Bindable var settings = container.settings
        let isDefaultEndpoint = settings.apiConfig.origin == APIConfig(baseURL: "", apiKey: "", kind: settings.apiKind).origin

        Form {
            Section {
                NavigationLink {
                    APIProfilesView(settings: settings) {
                        viewModel.syncWithActiveProfile()
                        editingKey = false
                    }
                } label: {
                    LabeledContent(tr("apiProfileTitle")) {
                        Text(settings.activeProfile.name)
                            .foregroundStyle(Color.secondaryText)
                            .lineLimit(1)
                    }
                }

                if settings.profiles.count > 1 {
                    Picker(tr("voiceProfile"), selection: $settings.voiceProfileId) {
                        Text(tr("voiceProfileFollow")).tag(String?.none)
                        ForEach(settings.profiles) { profile in
                            Text(profile.name).tag(String?.some(profile.id))
                        }
                    }
                }

                if settings.voiceAPIConfig.kind == .openAI {
                    speechModelField(tr("transcribeModel"), placeholder: OpenAIFormat.transcribeModel,
                                     value: settings.voiceProfile.transcribeModel) { name in
                        settings.setSpeechModels(profileId: settings.voiceProfile.id, transcribe: name,
                                                 speech: settings.voiceProfile.speechModel ?? "")
                    }
                    speechModelField(tr("speechModel"), placeholder: OpenAIFormat.speechModel,
                                     value: settings.voiceProfile.speechModel) { name in
                        settings.setSpeechModels(profileId: settings.voiceProfile.id,
                                                 transcribe: settings.voiceProfile.transcribeModel ?? "", speech: name)
                    }
                }

                if let balance = settings.accountBalance?.formattedDisplay {
                    LabeledContent(tr("accountBalanceLabel")) {
                        Text(balance)
                            .monospacedDigit()
                            .foregroundStyle(Color.secondaryText)
                    }
                }

                if let existing = settings.apiKey, !existing.isEmpty {
                    LabeledContent {
                        Text(tr("apiKeyVerified"))
                            .font(.footnote)
                            .foregroundStyle(Color.successText)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("apiKeySaved"))
                            Text(viewModel.maskedKey(existing))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if settings.hasAPIKey && !editingKey {
                    Button(tr("apiKeyEdit")) {
                        editingKey = true
                    }
                } else {
                    HStack(spacing: 8) {
                        Group {
                            if viewModel.revealKey {
                                TextField(tr("apiKeyPlaceholder"), text: $viewModel.apiKeyDraft)
                            } else {
                                SecureField(tr("apiKeyPlaceholder"), text: $viewModel.apiKeyDraft)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit {
                            Task {
                                await viewModel.submitAPIKey()
                                if settings.hasAPIKey && viewModel.keyError == nil { editingKey = false }
                            }
                        }

                        Button {
                            viewModel.revealKey.toggle()
                        } label: {
                            Image(systemName: viewModel.revealKey ? "eye.slash" : "eye")
                                .foregroundStyle(Color.secondaryText)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(-10)
                        .accessibilityLabel(tr(viewModel.revealKey ? "hideAPIKey" : "showAPIKey"))
                    }

                    Button {
                        Task {
                            await viewModel.submitAPIKey()
                            if settings.hasAPIKey && viewModel.keyError == nil { editingKey = false }
                        }
                    } label: {
                        // Plain HStack (not LabeledContent) so the title follows the
                        // button tint and dims like any system button when disabled.
                        HStack {
                            Text(tr(viewModel.verifyingKey ? "apiKeyVerifying" : (settings.hasAPIKey ? "save" : "confirm")))
                            Spacer()
                            if viewModel.verifyingKey {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(viewModel.verifyingKey || viewModel.apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if settings.hasAPIKey {
                        Button(tr("cancel")) {
                            viewModel.apiKeyDraft = ""
                            viewModel.keyError = nil
                            editingKey = false
                        }
                        .foregroundStyle(Color.secondaryText)
                    }
                }

                if let keyError = viewModel.keyError {
                    Text(keyError)
                        .font(.footnote)
                        .foregroundStyle(Color.errorText)
                }

                Link(destination: Self.apiKeysURL) {
                    LabeledContent {
                        Image(systemName: "arrow.up.right")
                            .font(.footnote)
                            .foregroundStyle(.tertiary)
                    } label: {
                        Text(tr("apiKeyGet"))
                    }
                }
            } header: {
                Text(tr("apiKeySection"))
                    .font(.footnote)
                    .fontWeight(.regular)
            }

            Section {
                HStack(spacing: 6) {
                    TextField(APIConfig.defaultBaseURL, text: $settings.apiBaseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onChange(of: settings.apiBaseURL) { _, _ in
                            viewModel.connectionStatus = nil
                        }

                    if !settings.apiBaseURL.isEmpty {
                        Button {
                            settings.apiBaseURL = ""
                            viewModel.connectionStatus = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(DSFont.rowTitle)
                                .foregroundStyle(Color.secondaryText)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(.vertical, -10)
                        .padding(.trailing, -8)
                        .accessibilityLabel(tr("clear"))
                    }
                }

                Button {
                    Task { await viewModel.testConnection() }
                } label: {
                    HStack {
                        Text(tr("testConnection"))
                        Spacer()
                        if viewModel.testingConnection {
                            ProgressView().controlSize(.small)
                        } else if let connectionStatus = viewModel.connectionStatus {
                            HStack(spacing: 4) {
                                Image(systemName: connectionStatus.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                Text(connectionStatus.text)
                                    .lineLimit(1)
                            }
                            .font(.footnote)
                            .foregroundStyle(connectionStatus.isError ? Color.errorText : Color.successText)
                        }
                    }
                }
                .disabled(!settings.hasAPIKey || viewModel.testingConnection)

                Button {
                    settings.apiBaseURL = settings.apiKind.defaultBaseURL
                    viewModel.connectionStatus = nil
                } label: {
                    Text(tr("apiBaseURLReset"))
                }
                .disabled(isDefaultEndpoint)

                if settings.hasAPIKey {
                    Button(role: .destructive) {
                        showRemoveKeyConfirm = true
                    } label: {
                        Text(tr("apiKeyRemove"))
                            .foregroundStyle(Color.errorText)
                    }
                }
            } header: {
                Text(tr("connectionSection"))
                    .font(.footnote)
                    .fontWeight(.regular)
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(tr("apiBaseURLFooter"))
                    if settings.apiConfig.isInsecureHTTP {
                        Text(tr("apiBaseURLInsecureWarning"))
                            .foregroundStyle(.orange)
                    }
                }
            }
        }
        .navigationTitle(tr("settingsCategoryAccountAPI"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
