import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Settings root grouped by purpose (design spec): 对话 (model, effort, system prompt), 显示 (appearance,
/// language, general), 账户与数据 (API account, data), then 关于. Detail pages push from each row.
struct SettingsView: View {
    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession

    var body: some View {
        SettingsScreen(container: container, windowSession: windowSession)
    }
}

private enum SettingsCategory: Hashable {
    case general
    case modelAndChat
    case accountAndAPI
    case dataAndPrivacy
    case about
}

private struct SettingsScreen: View {
    let container: AppContainer
    let windowSession: WindowSessionController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var viewModel: SettingsViewModel
    @State private var path: [SettingsCategory] = []
    @State private var showRemoveKeyConfirm = false

    init(container: AppContainer, windowSession: WindowSessionController) {
        self.container = container
        self.windowSession = windowSession
        _viewModel = State(initialValue: SettingsViewModel(container: container, toast: windowSession.toast))
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    var body: some View {
        @Bindable var viewModel = viewModel
        @Bindable var settings = container.settings

        NavigationStack(path: $path) {
            Form {
                chatSection(settings: settings)
                displaySection(settings: settings)
                accountDataSection
                aboutSection
            }
            .navigationTitle(tr("settings"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("done")) { dismiss() }
                        .disabled(viewModel.deletingAll || viewModel.importing)
                }
            }
            .navigationDestination(for: SettingsCategory.self) { category in
                switch category {
                case .general:
                    GeneralSettingsDetailView(container: container)
                case .modelAndChat:
                    ModelChatSettingsDetailView(container: container, viewModel: viewModel)
                case .accountAndAPI:
                    AccountAPISettingsDetailView(
                        container: container,
                        viewModel: viewModel,
                        showRemoveKeyConfirm: $showRemoveKeyConfirm
                    )
                case .dataAndPrivacy:
                    DataPrivacySettingsDetailView(container: container, viewModel: viewModel)
                case .about:
                    AboutSettingsDetailView(windowSession: windowSession, appVersion: appVersion)
                }
            }
        }
        .task {
            let requested = windowSession.router.settingsPage
            if let mapped = mapCategory(requested) {
                if path.last != mapped {
                    path = [mapped]
                }
                windowSession.router.settingsPage = .root
            }
        }
        .interactiveDismissDisabled(viewModel.historyBusy)
        .confirmationDialog(
            tr("apiKeyRemoveConfirmTitle"),
            isPresented: $showRemoveKeyConfirm,
            titleVisibility: .visible
        ) {
            Button(tr("apiKeyRemove"), role: .destructive) {
                viewModel.removeAPIKey()
            }
            Button(tr("cancel"), role: .cancel) {}
        } message: {
            Text(tr("apiKeyRemoveConfirmMessage"))
        }
        .overlay {
            ToastOverlay(isSheetContext: true)
                .environment(\.windowSession, windowSession)
        }
        .fileImporter(
            isPresented: $viewModel.showImporter,
            allowedContentTypes: [.zip],
            allowsMultipleSelection: false
        ) { result in
            viewModel.handlePickedImportFile(result)
        }
        .alert(
            tr("historyImportConfirmTitle"),
            isPresented: Binding(
                get: { viewModel.pendingImportURL != nil },
                set: { if !$0 { viewModel.cleanupPendingImport() } }
            )
        ) {
            Button(tr("cancel"), role: .cancel) {
                viewModel.cleanupPendingImport()
            }
            Button(tr("historyImportConfirm"), role: .destructive) {
                if let url = viewModel.pendingImportURL {
                    viewModel.pendingImportURL = nil
                    Task { await viewModel.runImport(from: url) }
                }
            }
        } message: {
            Text(tr("historyImportConfirmDescription"))
        }
        .alert(tr("deleteAllSessionsModalTitle"), isPresented: $viewModel.showDeleteAllConfirm) {
            Button(tr("cancel"), role: .cancel) {}
            Button(tr(viewModel.deletingAll ? "historyDeleting" : "deleteAllSessions"), role: .destructive) {
                Task { await viewModel.runDeleteAll() }
            }
            .disabled(viewModel.deletingAll)
        } message: {
            Text(tr("deleteAllSessionsModalDescription"))
        }
        .sheet(item: $viewModel.exportedItem, onDismiss: {
            viewModel.cleanupExportTempDir()
        }) { item in
            ActivityView(activityItems: [item.url])
                .ignoresSafeArea()
        }
        .preferredColorScheme(container.settings.theme.colorScheme)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: container.settings.theme)
    }

    private func mapCategory(_ page: AppRouter.SettingsPage) -> SettingsCategory? {
        switch page {
        case .root: nil
        case .general: .general
        case .modelAndChat: .modelAndChat
        case .accountAndAPI: .accountAndAPI
        case .dataAndPrivacy: .dataAndPrivacy
        case .about: .about
        }
    }

    /// Settings row label: monochrome outline SF Symbol in secondary gray, as in the system Settings app.
    private func rowLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
                .foregroundStyle(Color.primaryText)
        } icon: {
            Image(systemName: systemImage)
                .foregroundStyle(Color.secondaryText)
        }
    }

    private func groupHeader(_ key: String) -> some View {
        Text(tr(key))
            .font(.footnote)
            .fontWeight(.regular)
    }

    @ViewBuilder
    private func chatSection(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        let trimmedPrompt = settings.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        Section {
            NavigationLink(value: SettingsCategory.modelAndChat) {
                LabeledContent {
                    Text(AppSettings.modelDisplayInfo(for: settings.resolvedModel).shortName)
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                } label: {
                    rowLabel(tr("settingsDefaultModel"), systemImage: "cpu")
                }
            }
            .accessibilityIdentifier("settings.category.modelAndChat")

            Picker(selection: $settings.thinkingEffort) {
                ForEach(ThinkingEffort.allCases, id: \.self) { effort in
                    Text(effort.localizedName).tag(effort)
                }
            } label: {
                rowLabel(tr("thinkingEffortTitle"), systemImage: "atom")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.root.thinkingEffort")

            NavigationLink {
                SystemPromptSettingsView(settings: settings)
            } label: {
                LabeledContent {
                    Text(trimmedPrompt.isEmpty ? tr("systemPromptDefault") : trimmedPrompt)
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } label: {
                    rowLabel(tr("systemPromptTitle"), systemImage: "text.alignleft")
                }
            }
            .accessibilityIdentifier("settings.root.systemPrompt")
        } header: {
            groupHeader("settingsGroupChat")
        }
    }

    @ViewBuilder
    private func displaySection(settings: AppSettings) -> some View {
        @Bindable var settings = settings
        Section {
            Picker(selection: $settings.theme) {
                ForEach(ThemePreference.allCases) { preference in
                    Text(tr(themeTitleKey(preference))).tag(preference)
                }
            } label: {
                rowLabel(tr("appearance"), systemImage: "circle.lefthalf.filled")
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("settings.themePicker")

            // Language is the system per-app setting (Settings › Apps › Vitro › Language).
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                LabeledContent {
                    HStack(spacing: DSSpacing.xxs) {
                        Text(tr(settings.locale == .zhCN ? "settingsLocaleZhCN" : "settingsLocaleEnUS"))
                        Image(systemName: "arrow.up.forward")
                            .imageScale(.small)
                    }
                    .foregroundStyle(Color.secondaryText)
                } label: {
                    rowLabel(tr("settingsLocalePreference"), systemImage: "globe")
                }
            }
            .accessibilityHint(tr("settingsLocaleSystemHint"))
            .accessibilityIdentifier("settings.languageButton")

            NavigationLink(value: SettingsCategory.general) {
                rowLabel(tr("settingsCategoryGeneral"), systemImage: "gearshape")
            }
            .accessibilityIdentifier("settings.category.general")
        } header: {
            groupHeader("settingsGroupDisplay")
        }
    }

    private var accountDataSection: some View {
        let settings = container.settings
        let store = container.chatStore
        return Section {
            NavigationLink(value: SettingsCategory.accountAndAPI) {
                LabeledContent {
                    Text(settings.hasAPIKey ? settings.activeProfile.name : tr("apiKeyNotConfigured"))
                        .foregroundStyle(settings.hasAPIKey ? Color.secondaryText : Color.errorText)
                        .lineLimit(1)
                } label: {
                    rowLabel(tr("settingsCategoryAccountAPI"), systemImage: "key")
                }
            }
            .accessibilityIdentifier("settings.category.accountAndAPI")

            NavigationLink(value: SettingsCategory.dataAndPrivacy) {
                LabeledContent {
                    Text(tr("sessionCountFormat", ["count": String(store.sessions.count)]))
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                } label: {
                    rowLabel(tr("settingsCategoryDataPrivacy"), systemImage: "externaldrive")
                }
            }
            .accessibilityIdentifier("settings.category.dataAndPrivacy")
        } header: {
            groupHeader("settingsGroupAccountData")
        }
    }

    private var aboutSection: some View {
        Section {
            NavigationLink(value: SettingsCategory.about) {
                LabeledContent {
                    Text(appVersion)
                        .monospacedDigit()
                        .foregroundStyle(Color.secondaryText)
                        .lineLimit(1)
                } label: {
                    rowLabel(tr("settingsCategoryAbout"), systemImage: "info.circle")
                }
            }
            .accessibilityIdentifier("settings.category.about")
        }
    }

    private func themeTitleKey(_ preference: ThemePreference) -> String {
        switch preference {
        case .light: "avatarMenuSettingsDialogThemeSelectLightOption"
        case .dark: "avatarMenuSettingsDialogThemeSelectDarkOption"
        case .system: "avatarMenuSettingsDialogThemeSelectSystemOption"
        }
    }
}

// MARK: - Detail Pages

private struct GeneralSettingsDetailView: View {
    let container: AppContainer
    @State private var notificationStatus: GenerationNotificationAuthorization = .notDetermined

    var body: some View {
        @Bindable var settings = container.settings

        Form {
            Section {
                Picker(selection: $settings.ttsVoice) {
                    Text(tr("settingsTtsVoiceStella")).tag(TTSVoice.stella)
                    Text(tr("settingsTtsVoiceTide")).tag(TTSVoice.tide)
                } label: {
                    Label {
                        Text(tr("settingsTtsVoice"))
                    } icon: {
                        Image(systemName: "waveform")
                            .foregroundStyle(Color.secondaryText)
                    }
                }

                LocationSettingsView()
            } footer: {
                Text(tr("generalSectionFooter"))
            }

            Section {
                LabeledContent {
                    Text(notificationStatusLabel)
                        .foregroundStyle(Color.secondaryText)
                } label: {
                    Label {
                        Text(tr("settingsNotifications"))
                    } icon: {
                        Image(systemName: "bell")
                            .foregroundStyle(Color.secondaryText)
                    }
                }

                if notificationStatus != .authorized {
                    Button(tr(notificationStatus == .denied ? "notificationsOpenSystemSettings" : "notificationsEnableAction")) {
                        Task {
                            notificationStatus = await container.notifications.requestProminentAuthorization()
                        }
                    }
                    .foregroundStyle(Color.brandText)
                }
            }
        }
        .navigationTitle(tr("settingsCategoryGeneral"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            notificationStatus = await container.notifications.currentAuthorizationStatus()
        }
    }

    private var notificationStatusLabel: String {
        switch notificationStatus {
        case .authorized:
            return tr("notificationsStatusEnabled")
        case .provisional:
            return tr("notificationsStatusQuiet")
        case .denied, .notDetermined:
            return tr("notificationsStatusOff")
        }
    }
}

private struct ModelChatSettingsDetailView: View {
    let container: AppContainer
    @Bindable var viewModel: SettingsViewModel
    @FocusState private var customModelFocused: Bool

    var body: some View {
        @Bindable var settings = container.settings

        Form {
            Section {
                ForEach(viewModel.modelChoices, id: \.self) { choice in
                    let info = AppSettings.modelDisplayInfo(for: choice)
                    Button {
                        viewModel.selectPresetModel(choice)
                    } label: {
                        LabeledContent {
                            if viewModel.isModelSelected(choice) {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.name)
                                    .foregroundStyle(Color.primaryText)
                                Text(info.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(Color.secondaryText)
                                    .lineLimit(2)
                            }
                        }
                    }
                }

                Button {
                    viewModel.selectCustomModel()
                    customModelFocused = true
                } label: {
                    LabeledContent {
                        if viewModel.isCustomModel {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("modelCustomOption"))
                                .foregroundStyle(Color.primaryText)
                            Text(tr("modelCustomSubtitle"))
                                .font(.caption)
                                .foregroundStyle(Color.secondaryText)
                                .lineLimit(2)
                        }
                    }
                }

                if viewModel.isCustomModel {
                    TextField(tr("modelCustomPlaceholder"), text: $settings.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .focused($customModelFocused)
                }
            } header: {
                Text(tr("modelLabel"))
                    .font(.footnote)
                    .fontWeight(.regular)
            } footer: {
                Text(tr("modelFooter"))
            }

        }
        .navigationTitle(tr("settingsDefaultModel"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension ThinkingEffort {
    @MainActor var localizedName: String {
        switch self {
        case .low: tr("thinkingEffortLow")
        case .high: tr("thinkingEffortHigh")
        case .max: tr("thinkingEffortMax")
        }
    }
}

private struct AccountAPISettingsDetailView: View {
    let container: AppContainer
    @Bindable var viewModel: SettingsViewModel
    @Binding var showRemoveKeyConfirm: Bool
    @State private var editingKey = false

    private static let apiKeysURL = URL(string: "https://platform.deepseek.com/api_keys")!

    var body: some View {
        @Bindable var settings = container.settings
        let isDefaultEndpoint = settings.apiConfig.origin == APIConfig.defaultBaseURL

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
                        LabeledContent {
                            if viewModel.verifyingKey {
                                ProgressView().controlSize(.small)
                            }
                        } label: {
                            Text(tr(viewModel.verifyingKey ? "apiKeyVerifying" : (settings.hasAPIKey ? "save" : "confirm")))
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
                        .font(.callout)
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
                .padding(.horizontal, DSSpacing.md)
                .padding(.vertical, DSSpacing.sm)
                .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
                .listRowInsets(EdgeInsets(top: DSSpacing.md, leading: DSSpacing.lg, bottom: DSSpacing.md, trailing: DSSpacing.lg))

                Button {
                    Task { await viewModel.testConnection() }
                } label: {
                    LabeledContent {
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
                    } label: {
                        Text(tr("testConnection"))
                    }
                }
                .disabled(!settings.hasAPIKey || viewModel.testingConnection)

                Button {
                    settings.apiBaseURL = APIConfig.defaultBaseURL
                    viewModel.connectionStatus = nil
                } label: {
                    Text(tr("apiBaseURLReset"))
                        .foregroundStyle(isDefaultEndpoint ? Color.tertiaryText : Color.brandText)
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

private struct DataPrivacySettingsDetailView: View {
    let container: AppContainer
    @Bindable var viewModel: SettingsViewModel

    var body: some View {
        let store = container.chatStore

        Form {
            Section {
                Button {
                    viewModel.showImporter = true
                } label: {
                    LabeledContent {
                        if viewModel.importing {
                            ProgressView().controlSize(.small)
                        } else if let importStatus = viewModel.importStatus {
                            Text(importStatus.text)
                                .font(.footnote)
                                .foregroundStyle(importStatus.isError ? Color.errorText : Color.successText)
                                .lineLimit(1)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("historyImport"))
                                .foregroundStyle(Color.primaryText)
                            Text(tr(viewModel.importing ? "historyImporting" : "historyImportDescription"))
                                .font(.caption)
                                .foregroundStyle(Color.secondaryText)
                        }
                    }
                }
                .disabled(viewModel.historyBusy)

                Button {
                    Task { await viewModel.runExport() }
                } label: {
                    LabeledContent {
                        if viewModel.exporting {
                            ProgressView().controlSize(.small)
                        } else if let exportStatus = viewModel.exportStatus {
                            Text(exportStatus.text)
                                .font(.footnote)
                                .foregroundStyle(exportStatus.isError ? Color.errorText : Color.successText)
                                .lineLimit(1)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("exportAllLabel"))
                                .foregroundStyle(store.sessions.isEmpty ? Color.tertiaryText : Color.primaryText)
                            Text(tr(viewModel.exporting ? "historyExporting" : "historyExportDescription"))
                                .font(.caption)
                                .foregroundStyle(Color.secondaryText)
                        }
                    }
                }
                .disabled(viewModel.historyBusy || store.sessions.isEmpty)

                Button(role: .destructive) {
                    viewModel.showDeleteAllConfirm = true
                } label: {
                    LabeledContent {
                        if viewModel.deletingAll {
                            ProgressView().controlSize(.small)
                        }
                    } label: {
                        Text(tr("deleteAllSessions"))
                            .foregroundStyle(Color.errorText)
                    }
                }
                .disabled(viewModel.historyBusy)
            } header: {
                Text(tr("dataAndBackup"))
                    .font(.footnote)
                    .fontWeight(.regular)
            } footer: {
                Text(tr("dataSectionFooter", ["count": String(store.sessions.count)]))
            }

            Section {
                Text(tr("dataPrivacyNote"))
                    .font(.footnote)
                    .foregroundStyle(Color.secondaryText)
            }
        }
        .navigationTitle(tr("settingsCategoryDataPrivacy"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct AboutSettingsDetailView: View {
    let windowSession: WindowSessionController
    let appVersion: String

    var body: some View {
        Form {
            Section {
                Button {
                    UIPasteboard.general.string = appVersion
                    windowSession.toast.show(tr("versionCopied"), style: .success)
                } label: {
                    LabeledContent(tr("version")) {
                        Text(appVersion)
                            .monospacedDigit()
                            .foregroundStyle(Color.secondaryText)
                    }
                }
                .foregroundStyle(Color.primaryText)
                .contextMenu {
                    Button {
                        UIPasteboard.general.string = appVersion
                        windowSession.toast.show(tr("versionCopied"), style: .success)
                    } label: {
                        Label(tr("copyVersion"), systemImage: "doc.on.doc")
                    }
                }

                NavigationLink(tr("openSourceLicenses")) {
                    OpenSourceLicensesView()
                }
            } footer: {
                Text(tr("openSource"))
            }
        }
        .navigationTitle(tr("settingsCategoryAbout"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

#if DEBUG
#Preview("Settings · Light ZH") {
    let container = AppContainer.preview(locale: .zhCN, theme: .light)
    SettingsView()
        .environment(\.appContainer, container)
        .environment(\.windowSession, WindowSessionController())
        .environment(\.locale, AppLocale.zhCN.foundationLocale)
        .preferredColorScheme(.light)
}

#Preview("Settings · Dark AX3") {
    let container = AppContainer.preview(locale: .zhCN, theme: .dark)
    SettingsView()
        .environment(\.appContainer, container)
        .environment(\.windowSession, WindowSessionController())
        .environment(\.locale, AppLocale.zhCN.foundationLocale)
        .environment(\.dynamicTypeSize, .accessibility3)
        .preferredColorScheme(.dark)
}
#endif
