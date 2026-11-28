import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DataPrivacySettingsDetailView: View {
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
