import SwiftUI

/// Subpage listing named API profiles with Keychain-isolated credentials.
struct APIProfilesView: View {
    var settings: AppSettings
    var onProfileChanged: () -> Void

    @State private var showAddSheet = false
    @State private var renameTarget: APIProfile?
    @State private var renameDraft = ""

    var body: some View {
        Form {
            Section {
                ForEach(settings.profiles) { profile in
                    let isActive = (profile.id == settings.activeProfileId)
                    let hasKey = settings.hasAPIKey(for: profile.id)
                    let host = URL(string: profile.baseURL)?.host ?? profile.baseURL
                    Button {
                        settings.selectProfile(profile.id)
                        onProfileChanged()
                    } label: {
                        LabeledContent {
                            if isActive {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.brand)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name)
                                    .foregroundStyle(Color.primaryText)
                                Text("\(host) · \(tr(hasKey ? "apiKeyVerified" : "apiProfileNoKey"))")
                                    .font(.caption)
                                    .foregroundStyle(Color.secondaryText)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .contextMenu {
                        profileActions(for: profile)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        profileActions(for: profile)
                    }
                }
            } footer: {
                Text(tr("apiProfileFooter"))
            }

            Section {
                Button {
                    showAddSheet = true
                } label: {
                    Label(tr("apiProfileAdd"), systemImage: "plus")
                }
            }
        }
        .navigationTitle(tr("apiProfileTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAddSheet) {
            AddAPIProfileSheet(settings: settings, onAdded: onProfileChanged)
        }
        .alert(tr("apiProfileRename"), isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField(tr("apiProfileNamePlaceholder"), text: $renameDraft)
            Button(tr("cancel"), role: .cancel) {}
            Button(tr("save")) {
                if let target = renameTarget {
                    settings.updateProfile(id: target.id, name: renameDraft)
                }
            }
        }
    }

    @ViewBuilder
    private func profileActions(for profile: APIProfile) -> some View {
        Button {
            renameDraft = profile.name
            renameTarget = profile
        } label: {
            Label(tr("sessionItemMenuRenameOption"), systemImage: "pencil")
        }
        if settings.profiles.count > 1 {
            Button(role: .destructive) {
                if settings.deleteProfile(profile.id) {
                    onProfileChanged()
                }
            } label: {
                Label(tr("delete"), systemImage: "trash")
            }
        }
    }
}

struct AddAPIProfileSheet: View {
    var settings: AppSettings
    var onAdded: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var kind = APIKind.deepSeek
    @State private var baseURL = APIConfig.defaultBaseURL
    @State private var apiKey = ""
    @State private var model = ChatModel.default

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(tr("apiProfileNamePlaceholder"), text: $name)
                    Picker(tr("apiKind"), selection: $kind) {
                        ForEach(APIKind.allCases) { kind in
                            Text(kind == .openAI ? tr("apiKindOpenAI") : kind.displayName).tag(kind)
                        }
                    }
                    .onChange(of: kind) { _, newKind in
                        baseURL = newKind.defaultBaseURL
                        model = newKind == .deepSeek ? ChatModel.default : newKind == .anthropic ? "claude-opus-5-5" : ""
                    }
                    TextField(APIConfig.defaultBaseURL, text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(tr("apiProfileOptionalKey"), text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField(ChatModel.default, text: $model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle(tr("apiProfileAdd"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(tr("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    // Only the user knows an OpenAI-compatible service's model names.
                    Button(tr("save")) {
                        settings.addProfile(name: name, baseURL: baseURL, model: model, apiKey: apiKey, kind: kind)
                        onAdded()
                        dismiss()
                    }
                    .disabled(kind == .openAI && model.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
