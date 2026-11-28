import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct AboutSettingsDetailView: View {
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
