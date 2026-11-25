import SwiftUI

/// Subpage for choosing a built-in system prompt preset or authoring custom instructions.
struct SystemPromptSettingsView: View {
    @Bindable var settings: AppSettings

    var body: some View {
        let presets = AppSettings.systemPromptPresets(for: settings.locale)
        let trimmedCurrent = settings.customSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)

        Form {
            Section {
                ForEach(presets) { preset in
                    Button {
                        settings.customSystemPrompt = preset.prompt
                    } label: {
                        LabeledContent {
                            if trimmedCurrent == preset.prompt {
                                Image(systemName: "checkmark")
                                    .fontWeight(.semibold)
                                    .foregroundStyle(Color.accentColor)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(tr(preset.titleKey))
                                    .foregroundStyle(Color.primaryText)
                                Text(tr(preset.subtitleKey))
                                    .font(.caption)
                                    .foregroundStyle(Color.secondaryText)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            } header: {
                Text(tr("systemPromptPresets"))
                    .font(.footnote)
                    .fontWeight(.regular)
            }

            Section {
                ZStack(alignment: .topLeading) {
                    if settings.customSystemPrompt.isEmpty {
                        Text(tr("systemPromptPlaceholder"))
                            .font(DSFont.body)
                            .foregroundStyle(Color.tertiaryText)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $settings.customSystemPrompt)
                        .font(DSFont.body)
                        .frame(minHeight: 130)
                        .scrollContentBackground(.hidden)
                }

                if !trimmedCurrent.isEmpty {
                    Button(tr("systemPromptReset"), role: .destructive) {
                        settings.customSystemPrompt = ""
                    }
                }
            } header: {
                Text(tr("systemPromptCustom"))
                    .font(.footnote)
                    .fontWeight(.regular)
            } footer: {
                Text(tr("systemPromptFooter"))
            }
        }
        .navigationTitle(tr("systemPromptTitle"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
