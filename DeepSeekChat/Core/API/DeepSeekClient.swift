import Foundation

/// Abstraction over the DeepSeek HTTP / SSE API client so stores, controllers, and tests
/// can substitute deterministic mocks without hitting the network.
protocol DeepSeekClientProtocol: Sendable {
    @discardableResult
    func verifyAPIKey(_ config: APIConfig) async throws -> [String]

    func fetchBalance(_ config: APIConfig) async throws -> AccountBalance

    func uploadFile(
        _ config: APIConfig,
        data: Data,
        filename: String,
        mimeType: String,
        purpose: FilePurpose?
    ) async throws -> FileObject

    func deleteFile(_ config: APIConfig, fileId: String) async throws

    func streamMessage(_ config: APIConfig, body: CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error>

    func transcribe(
        _ config: APIConfig,
        audio: Data,
        filename: String,
        mimeType: String
    ) async throws -> String

    func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error>
}

/// Default production client backed by `DeepSeekAPI`.
struct LiveDeepSeekClient: DeepSeekClientProtocol, Sendable {
    init() {}

    @discardableResult
    func verifyAPIKey(_ config: APIConfig) async throws -> [String] {
        try await DeepSeekAPI.verifyAPIKey(config)
    }

    func fetchBalance(_ config: APIConfig) async throws -> AccountBalance {
        try await DeepSeekAPI.fetchBalance(config)
    }

    func uploadFile(
        _ config: APIConfig,
        data: Data,
        filename: String,
        mimeType: String,
        purpose: FilePurpose?
    ) async throws -> FileObject {
        try await DeepSeekAPI.uploadFile(config, data: data, filename: filename, mimeType: mimeType, purpose: purpose)
    }

    func deleteFile(_ config: APIConfig, fileId: String) async throws {
        try await DeepSeekAPI.deleteFile(config, fileId: fileId)
    }

    func streamMessage(_ config: APIConfig, body: CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error> {
        DeepSeekAPI.streamMessage(config, body: body)
    }

    func transcribe(_ config: APIConfig, audio: Data, filename: String, mimeType: String) async throws -> String {
        try await DeepSeekAPI.transcribe(config, audio: audio, filename: filename, mimeType: mimeType)
    }

    func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error> {
        DeepSeekAPI.synthesize(config, text: text, voice: voice)
    }
}
