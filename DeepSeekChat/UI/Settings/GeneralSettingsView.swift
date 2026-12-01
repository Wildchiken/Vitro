import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct GeneralSettingsDetailView: View {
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

                NavigationLink {
                    QuickPromptsSettingsView(settings: container.settings)
                } label: {
                    Label {
                        Text(tr("quickPromptsTitle"))
                    } icon: {
                        Image(systemName: "text.bubble")
                            .foregroundStyle(Color.secondaryText)
                    }
                }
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

/// Edits the starter prompts shown on the empty chat screen.
struct QuickPromptsSettingsView: View {
    @Bindable var settings: AppSettings
    @State private var items: [String] = []
    @FocusState private var focusedIndex: Int?

    var body: some View {
        Form {
            Section {
                Toggle(tr("quickPromptsShow"), isOn: $settings.showQuickPrompts)
                    .tint(Color.brand)
                    .accessibilityIdentifier("settings.quickPrompts.show")
            } footer: {
                Text(tr("quickPromptsFooter"))
            }

            Section {
                ForEach(items.indices, id: \.self) { index in
                    TextField(tr("quickPromptsPlaceholder"), text: Binding(
                        get: { items.indices.contains(index) ? items[index] : "" },
                        set: { if items.indices.contains(index) { items[index] = $0; save() } }
                    ), axis: .vertical)
                    .lineLimit(1...4)
                    .focused($focusedIndex, equals: index)
                }
                .onDelete { offsets in
                    items.remove(atOffsets: offsets)
                    save()
                }
                .onMove { from, to in
                    items.move(fromOffsets: from, toOffset: to)
                    save()
                }

                if items.count < 6 {
                    Button {
                        items.append("")
                        save()
                        focusedIndex = items.count - 1
                    } label: {
                        Text(tr("quickPromptsAdd"))
                    }
                }
            }

            if settings.customQuickPrompts != nil {
                Section {
                    Button(tr("quickPromptsReset")) {
                        settings.customQuickPrompts = nil
                        items = settings.quickPrompts
                    }
                }
            }
        }
        .navigationTitle(tr("quickPromptsTitle"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { EditButton() }
        .onAppear { items = settings.quickPrompts }
    }

    private func save() {
        settings.customQuickPrompts = items
    }
}
