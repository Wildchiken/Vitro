import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ModelChatSettingsDetailView: View {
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
