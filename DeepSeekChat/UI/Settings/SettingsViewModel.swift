import Foundation
import Observation
import Security
import UIKit

/// Encapsulates Settings form side effects (API verification, connection testing, ZIP import/export, history purge).
@MainActor
@Observable
final class SettingsViewModel {
    struct StatusMessage {
        var text: String
        var isError: Bool
    }

    struct ExportedFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    // API key form
    var apiKeyDraft = ""
    var revealKey = false
    var verifyingKey = false
    var keyError: String?
    var testingConnection = false
    var refreshingModels = false
    var modelRefreshError: String?
    var connectionStatus: StatusMessage?

    // Model picker (single source of truth)
    var isCustomModel: Bool

    // History import / export / delete all
    var showImporter = false
    var pendingImportURL: URL?
    var importing = false
    var importStatus: StatusMessage?
    var exporting = false
    var exportStatus: StatusMessage?
    var exportedItem: ExportedFile?
    var exportTempDir: URL?
    var showDeleteAllConfirm = false
    var deletingAll = false

    private let container: AppContainer
    var toast: any ToastPresenting

    init(container: AppContainer, toast: (any ToastPresenting)? = nil) {
        self.container = container
        self.toast = toast ?? container.fallbackToast
        let choices = Self.buildModelChoices(for: container.settings)
        self.isCustomModel = !choices.contains(container.settings.resolvedModel)
    }

    var historyBusy: Bool {
        importing || exporting || deletingAll || container.chatStore.importingHistory
    }

    var modelChoices: [String] {
        Self.buildModelChoices(for: container.settings)
    }

    private static func buildModelChoices(for settings: AppSettings) -> [String] {
        var result = settings.offeredPresetModels
        for item in settings.availableModels where !result.contains(item) {
            result.append(item)
        }
        return result
    }

    func isModelSelected(_ choice: String) -> Bool {
        !isCustomModel && container.settings.resolvedModel == choice
    }

    func selectPresetModel(_ choice: String) {
        isCustomModel = false
        container.settings.model = choice
    }

    func selectCustomModel() {
        isCustomModel = true
    }

    func syncWithActiveProfile() {
        apiKeyDraft = ""
        revealKey = false
        keyError = nil
        connectionStatus = nil
        let choices = Self.buildModelChoices(for: container.settings)
        isCustomModel = !choices.contains(container.settings.resolvedModel)
    }

    func removeAPIKey() {
        container.settings.apiKey = nil
        keyError = nil
        connectionStatus = nil
    }

    func maskedKey(_ key: String) -> String {
        if key.count <= 8 { return String(repeating: "•", count: key.count) }
        return "\(key.prefix(4))••••\(key.suffix(4))"
    }

    func submitAPIKey() async {
        let trimmed = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !verifyingKey else { return }
        verifyingKey = true
        keyError = nil
        connectionStatus = nil
        defer { verifyingKey = false }

        let config = APIConfig(baseURL: container.settings.apiBaseURL, apiKey: trimmed, kind: container.settings.apiKind)
        do {
            let models = try await container.client.verifyAPIKey(config)
            container.settings.apiKey = trimmed
            if !models.isEmpty { container.settings.availableModels = models }
            // Another service doesn't know DeepSeek's model names: start on one it listed.
            if config.kind != .deepSeek, !models.isEmpty, !models.contains(container.settings.model) {
                let newest = models.reversed()
                container.settings.model = models.first { $0 == "claude-opus-5-5" }
                    ?? newest.first { $0.hasPrefix(config.kind == .anthropic ? "claude-opus" : "gpt-") } ?? models[0]
            }
            apiKeyDraft = ""
            let status = container.settings.lastKeychainStatus
            if status == errSecSuccess {
                toast.show(tr("apiKeySaved"), style: .success)
            } else {
                // The key works for this launch but won't survive a restart; say so instead of "saved".
                keyError = tr("apiKeyKeychainFailed", ["code": String(status)])
            }
        } catch {
            switch APIErrorCondition.classify(error) {
            case .unauthorized:
                keyError = tr("apiKeyInvalid")
            case .network:
                keyError = tr("commonNetworkErrorToast")
            default:
                keyError = tr("apiKeyVerificationFailed", ["message": connectionMessage(error)])
            }
        }
    }

    /// Pulls the model list from the active endpoint (`GET /models`) and keeps it for this profile, so a
    /// model the provider adds later is one tap away.
    func refreshModels() async {
        guard container.settings.hasAPIKey, !refreshingModels else { return }
        refreshingModels = true
        modelRefreshError = nil
        defer { refreshingModels = false }
        do {
            let models = try await container.client.verifyAPIKey(container.settings.apiConfig)
            let unique = models.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            container.settings.availableModels = unique
            toast.show(tr("modelsRefreshed", ["count": String(unique.count)]), style: .success)
        } catch {
            modelRefreshError = switch APIErrorCondition.classify(error) {
            case .unauthorized: tr("apiKeyInvalid")
            case .network: tr("commonNetworkErrorToast")
            default: connectionMessage(error)
            }
        }
    }

    /// A page where a model list should be, or a redirect to another host, means the address is wrong; say that
    /// rather than the raw reply.
    private func connectionMessage(_ error: Error) -> String {
        let api = error as? APIError
        let wrongAddress = api?.kind == .protocolError || (300..<400).contains(api?.status ?? 0)
        return wrongAddress ? tr("replyUnexpectedResponse") : error.localizedDescription
    }

    func testConnection() async {
        guard container.settings.hasAPIKey, !testingConnection else { return }
        testingConnection = true
        connectionStatus = nil
        defer { testingConnection = false }

        do {
            let models = try await container.client.verifyAPIKey(container.settings.apiConfig)
            if !models.isEmpty { container.settings.availableModels = models }
            connectionStatus = StatusMessage(text: tr("connectionSuccess"), isError: false)
        } catch {
            let msg: String = switch APIErrorCondition.classify(error) {
            case .unauthorized: tr("apiKeyInvalid")
            case .network: tr("commonNetworkErrorToast")
            default: connectionMessage(error)
            }
            connectionStatus = StatusMessage(text: msg, isError: true)
        }
    }

    func handlePickedImportFile(_ result: Result<[URL], Error>) {
        guard case let .success(urls) = result, let picked = urls.first else { return }
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ds-import-\(UUID().uuidString).zip")
        do {
            try FileManager.default.copyItem(at: picked, to: tempURL)
            pendingImportURL = tempURL
        } catch {
            importStatus = StatusMessage(text: tr("historyImportFailed"), isError: true)
        }
    }

    func cleanupPendingImport() {
        if let url = pendingImportURL {
            pendingImportURL = nil
            try? FileManager.default.removeItem(at: url)
        }
    }

    func cleanupExportTempDir() {
        if let dir = exportTempDir {
            exportTempDir = nil
            try? FileManager.default.removeItem(at: dir)
        }
    }

    func runImport(from url: URL) async {
        importing = true
        importStatus = nil
        defer {
            importing = false
            try? FileManager.default.removeItem(at: url)
        }

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try HistoryArchive.importArchive(from: url)
            }.value
            let count = try await container.chatStore.replaceHistory(sessions: result.sessions, files: result.files)
            let msg = tr(count == 1 ? "historyImportedOne" : "historyImported", ["count": String(count)])
            importStatus = StatusMessage(text: msg, isError: false)
        } catch let error as HistoryArchiveError {
            importStatus = StatusMessage(text: error.message.text, isError: true)
        } catch {
            importStatus = StatusMessage(text: tr("historyImportFailed"), isError: true)
        }
    }

    func runExport() async {
        exporting = true
        exportStatus = nil
        defer { exporting = false }

        do {
            let sessions = try await container.chatStore.sessionsForExport()
            let locale = container.settings.locale
            let repository = container.repository
            let url = try await Task.detached(priority: .userInitiated) {
                try HistoryArchive.exportArchive(
                    sessions: sessions,
                    loadFile: { repository.loadFileSync($0) },
                    locale: locale
                )
            }.value
            exportTempDir = url.deletingLastPathComponent()
            exportedItem = ExportedFile(url: url)
        } catch let error as HistoryArchiveError {
            exportStatus = StatusMessage(text: tr("historyExportFailed", ["message": error.message.text]), isError: true)
        } catch {
            exportStatus = StatusMessage(text: tr("historyExportFailed", ["message": error.localizedDescription]), isError: true)
        }
    }

    func runDeleteAll() async {
        guard !deletingAll else { return }
        deletingAll = true
        defer { deletingAll = false }

        do {
            _ = try await container.chatStore.replaceHistory(sessions: [], files: [])
            importStatus = nil
            exportStatus = nil
            toast.show(tr("historyDeleted"), style: .success)
        } catch {
            toast.show(tr("historyDeleteFailed"), style: .error)
        }
    }
}
