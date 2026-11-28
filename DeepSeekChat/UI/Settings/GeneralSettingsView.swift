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
