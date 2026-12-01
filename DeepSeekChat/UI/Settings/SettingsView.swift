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

enum SettingsCategory: Hashable {
    case general
    case modelAndChat
    case accountAndAPI
    case dataAndPrivacy
    case about
}

struct SettingsScreen: View {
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
        // A form of actions and values: here blue is what says "tappable", against the neutral window tint.
        .tint(Color.brand)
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
