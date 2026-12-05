import Foundation

/// Endpoint + credentials snapshot used for one request.
struct APIConfig: Sendable {
    var baseURL: String
    var apiKey: String

    static let defaultBaseURL = "https://api.deepseek.com"

    /// Base URL without trailing slashes or accidental `/anthropic/v1`, `/anthropic`, or `/v1` suffixes.
    var origin: String {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        let lower = value.lowercased()
        for suffix in ["/anthropic/v1", "/anthropic", "/v1"] where lower.hasSuffix(suffix) {
            value.removeLast(suffix.count)
            break
        }
        while value.hasSuffix("/") { value.removeLast() }
        guard !value.isEmpty else { return Self.defaultBaseURL }
        if value.contains("://") { return value }
        // A bare host: https, except on this device, where a local gateway rarely has a certificate.
        let authority = value.lowercased().prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        let host = authority.hasPrefix("[") ? authority.prefix { $0 != "]" } + "]" : authority.prefix { $0 != ":" }
        let local = ["localhost", "127.0.0.1", "[::1]"].contains(String(host))
        return (local ? "http://" : "https://") + value
    }

    /// True when the normalized endpoint uses cleartext HTTP to a non-loopback host.
    var isInsecureHTTP: Bool {
        guard let url = URL(string: origin), url.scheme?.lowercased() == "http" else {
            return origin.lowercased().hasPrefix("http://")
        }
        let host = url.host?.lowercased()
        return host != "localhost" && host != "127.0.0.1" && host != "::1"
    }

    /// Prefix of the Anthropic-compatible API.
    var anthropicBase: String { origin + "/anthropic/v1" }
    /// Speech tools prefix (ASR / TTS).
    var toolsBase: String { origin + "/v1/tools" }
}

/// Read-aloud voices supported by the TTS endpoint.
enum TTSVoice: String, Codable, CaseIterable, Sendable, Identifiable {
    case stella
    case tide
    var id: String { rawValue }
}

/// DeepSeek API client. No backend: the app talks to the configured API origin directly.
enum DeepSeekAPI {
    /// Required for the Files API and when referencing images by file_id.
    static let filesBeta = "files-api-2025-04-14"
    /// TTS output: raw PCM, 24 kHz, mono, 16-bit little-endian.
    static let ttsSampleRate: Double = 24_000

    static let session: URLSession = {
        let configuration = makeConfiguration()
        return URLSession(configuration: configuration, delegate: SameOriginRedirects(), delegateQueue: nil)
    }()

    private static let streamingDelegate = StreamingSessionDelegate()

    private static let streamSession: URLSession = {
        let configuration = makeConfiguration()
        return URLSession(configuration: configuration, delegate: streamingDelegate, delegateQueue: nil)
    }()

    static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.default
        // Requests carry the API key, attachments and recordings: none of that may be written to a disk cache.
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Thinking + search can take a while before the first byte; the server sends pings.
        configuration.timeoutIntervalForRequest = 600
        configuration.timeoutIntervalForResource = 60 * 60
        configuration.waitsForConnectivity = false
        return configuration
    }

    /// The key and the chat go only to the configured host. A redirect is followed only when it stays on the same
    /// scheme, host and port, or upgrades http to https on the same host.
    static func allowsRedirect(from original: URL?, to target: URL?) -> Bool {
        guard let original, let target,
              let from = original.scheme?.lowercased(), let to = target.scheme?.lowercased(),
              let host = original.host?.lowercased(), host == target.host?.lowercased() else { return false }
        let fromPort = original.port ?? (from == "https" ? 443 : 80)
        let toPort = target.port ?? (to == "https" ? 443 : 80)
        if from == to { return fromPort == toPort }
        return from == "http" && to == "https" && (fromPort == toPort || (fromPort == 80 && toPort == 443))
    }

    /// Versions up to 1.1.0 let requests land in the shared URL cache. Removes that once.
    static func purgeCachedResponsesFromEarlierVersions(defaults: UserDefaults = .standard) {
        let flag = "purgedURLCacheAfter110"
        guard !defaults.bool(forKey: flag) else { return }
        URLCache.shared.removeAllCachedResponses()
        // Removing entries leaves their bytes in the database file, so the files go too.
        if let bundleId = Bundle.main.bundleIdentifier,
           let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let directory = caches.appendingPathComponent(bundleId, isDirectory: true)
            for name in ["Cache.db", "Cache.db-shm", "Cache.db-wal", "fsCachedData"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
        }
        defaults.set(true, forKey: flag)
    }

    // MARK: Plumbing

    private static func url(_ string: String) throws -> URL {
        guard let url = URL(string: string) else {
            throw APIError(kind: .network, message: "Invalid URL: \(string)")
        }
        return url
    }

    private static func anthropicHeaders(_ request: inout URLRequest, apiKey: String, beta: Bool) {
        // DeepSeek's compatible auth header (Authorization: Bearer also works).
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        if beta { request.setValue(filesBeta, forHTTPHeaderField: "anthropic-beta") }
    }

    static func errorMessage(from data: Data, fallback: String) -> String {
        if let body = try? JSONDecoder().decode(APIErrorBody.self, from: data) {
            return body.error.message
        }
        let text = String(decoding: data, as: UTF8.self)
        return text.isEmpty ? fallback : text
    }

    private static func mapTransportError(_ error: Error) -> Error {
        if error is CancellationError || Task.isCancelled { return CancellationError() }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return CancellationError() }
            return APIError(kind: .network, message: urlError.localizedDescription)
        }
        return error
    }

    /// Perform a request and return the body; non-2xx becomes `APIError(.http)`.
    static func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw mapTransportError(error)
        }
        guard let http = response as? HTTPURLResponse else {
            throw APIError(kind: .protocolError, message: "Invalid response")
        }
        guard (200..<300).contains(http.statusCode) else {
            let fallback = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw APIError(kind: .http, message: errorMessage(from: data, fallback: fallback), status: http.statusCode)
        }
        return (data, http)
    }

    /// Opens a streaming request delivering raw OS data chunks (avoiding per-byte async overhead).
    private static func openChunkStream(
        _ request: URLRequest,
        expectedContentType: String? = nil
    ) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = streamSession.dataTask(with: request)
            let entry = StreamingSessionDelegate.Entry(
                continuation: continuation,
                expectedContentType: expectedContentType
            )
            streamingDelegate.register(entry, for: task.taskIdentifier)
            continuation.onTermination = { _ in
                streamingDelegate.cancel(taskIdentifier: task.taskIdentifier)
                task.cancel()
            }
            task.resume()
        }
    }

    // MARK: Endpoints

    /// GET /models to verify an API key (free). Returns sorted unique model IDs if exposed.
    @discardableResult
    static func verifyAPIKey(_ config: APIConfig) async throws -> [String] {
        var request = URLRequest(url: try url(config.origin + "/models"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15
        let (data, _) = try await send(request)
        return try modelIDs(from: data)
    }

    static func modelIDs(from data: Data) throws -> [String] {
        struct ModelsResponse: Decodable {
            struct Item: Decodable { var id: String }
            var data: [Item]?
        }
        // A 200 alone proves nothing: any web page answers with one. A model list is what says this is the API.
        guard let decoded = try? JSONDecoder().decode(ModelsResponse.self, from: data),
              let items = decoded.data else {
            throw APIError(kind: .protocolError, message: "Not an API response")
        }
        return Array(Set(items.map(\.id).filter { !$0.isEmpty })).sorted()
    }

    /// GET /user/balance to query account credit for the current API profile.
    static func fetchBalance(_ config: APIConfig) async throws -> AccountBalance {
        var request = URLRequest(url: try url(config.origin + "/user/balance"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        let (data, _) = try await send(request)
        do {
            return try JSONDecoder().decode(AccountBalance.self, from: data)
        } catch {
            throw APIError(kind: .protocolError, message: String(decoding: data, as: UTF8.self))
        }
    }

    /// POST /anthropic/v1/files. No purpose for images; `purpose` must precede `file`.
    static func uploadFile(_ config: APIConfig, data: Data, filename: String, mimeType: String,
                           purpose: FilePurpose?) async throws -> FileObject {
        var form = MultipartForm()
        if let purpose { form.addField(name: "purpose", value: purpose.rawValue) }
        form.addFile(name: "file", filename: filename, mimeType: mimeType.isEmpty ? "application/octet-stream" : mimeType, data: data)
        var request = URLRequest(url: try url(config.anthropicBase + "/files"))
        request.httpMethod = "POST"
        anthropicHeaders(&request, apiKey: config.apiKey, beta: true)
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.finalize()
        let (body, _) = try await send(request)
        do {
            return try JSONDecoder().decode(FileObject.self, from: body)
        } catch {
            throw APIError(kind: .protocolError, message: String(decoding: body, as: UTF8.self))
        }
    }

    /// DELETE /anthropic/v1/files/{file_id}
    static func deleteFile(_ config: APIConfig, fileId: String) async throws {
        let escaped = fileId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fileId
        var request = URLRequest(url: try url(config.anthropicBase + "/files/" + escaped))
        request.httpMethod = "DELETE"
        anthropicHeaders(&request, apiKey: config.apiKey, beta: true)
        _ = try await send(request)
    }

    /// POST /anthropic/v1/messages (stream: true). Yields events until message_stop.
    /// Pings, keep-alive comments and unparsable payloads are skipped. Cancelling the consuming task
    /// cancels the HTTP request.
    static func streamMessage(_ config: APIConfig, body: CreateMessageRequest) -> AsyncThrowingStream<MessageStreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    var request = URLRequest(url: try url(config.anthropicBase + "/messages"))
                    request.httpMethod = "POST"
                    anthropicHeaders(&request, apiKey: config.apiKey, beta: body.hasFile)
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.httpBody = try JSONEncoder().encode(body)

                    var decoder = SSEDecoder()
                    for try await chunk in openChunkStream(request, expectedContentType: "text/event-stream") {
                        for sse in decoder.push(chunk) {
                            let data = Data(sse.data.utf8)
                            if let error = try? JSONDecoder().decode(APIErrorBody.self, from: data) {
                                throw APIError(kind: .stream, message: error.error.message)
                            }
                            if sse.event == "error" {
                                throw APIError(kind: .stream, message: sse.data)
                            }
                            guard let event = MessageStreamEvent.parse(data) else { continue }
                            continuation.yield(event)
                            if event == .messageStop {
                                continuation.finish()
                                return
                            }
                        }
                    }
                    // The server gave no error content: don't guess why the stream broke.
                    throw APIError(kind: .interrupted, message: "")
                } catch {
                    continuation.finish(throwing: mapTransportError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// ASR: WAV (mono 16-bit PCM) or Ogg Opus, ≤ 120 s and ≤ 8 MiB; returns the full transcript.
    static func transcribe(_ config: APIConfig, audio: Data, filename: String = "recording.wav",
                           mimeType: String = "audio/wav") async throws -> String {
        var form = MultipartForm()
        form.addFile(name: "file", filename: filename, mimeType: mimeType, data: audio)
        var request = URLRequest(url: try url(config.toolsBase + "/asr"))
        request.httpMethod = "POST"
        request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue(form.contentType, forHTTPHeaderField: "Content-Type")
        request.httpBody = form.finalize()
        request.timeoutInterval = 120
        let (data, _) = try await send(request)
        struct Body: Decodable { var text: String }
        guard let body = try? JSONDecoder().decode(Body.self, from: data) else {
            throw APIError(kind: .protocolError, message: String(decoding: data, as: UTF8.self))
        }
        return body.text
    }

    /// TTS: returns a raw PCM byte stream (24 kHz mono s16le). The server filters code blocks,
    /// tables, citation marks and long formulas by default.
    static func synthesize(_ config: APIConfig, text: String, voice: TTSVoice) -> AsyncThrowingStream<Data, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    var request = URLRequest(url: try url(config.toolsBase + "/tts"))
                    request.httpMethod = "POST"
                    request.setValue("Bearer \(config.apiKey)", forHTTPHeaderField: "Authorization")
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    let payload: [String: Any] = [
                        "text": text, "voice_id": voice.rawValue, "format": "pcm", "filter_markdown": true,
                    ]
                    request.httpBody = try JSONSerialization.data(withJSONObject: payload)
                    var pending = Data()
                    pending.reserveCapacity(4800)
                    for try await chunk in openChunkStream(request) {
                        if pending.isEmpty && chunk.count >= 4800 {
                            continuation.yield(chunk)
                        } else {
                            pending.append(chunk)
                            // ~100 ms of 24 kHz mono PCM per chunk.
                            if pending.count >= 4800 {
                                continuation.yield(pending)
                                pending.removeAll(keepingCapacity: true)
                            }
                        }
                    }
                    if !pending.isEmpty { continuation.yield(pending) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: mapTransportError(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Minimal multipart/form-data builder.
struct MultipartForm {
    let boundary = "Boundary-\(UUID().uuidString)"
    private var body = Data()

    var contentType: String { "multipart/form-data; boundary=\(boundary)" }

    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
    }

    mutating func addField(name: String, value: String) {
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(Self.escape(name))\"\r\n\r\n".utf8))
        body.append(Data("\(value)\r\n".utf8))
    }

    mutating func addFile(name: String, filename: String, mimeType: String, data: Data) {
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(Self.escape(name))\"; filename=\"\(Self.escape(filename))\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(data)
        body.append(Data("\r\n".utf8))
    }

    func finalize() -> Data {
        var result = body
        result.append(Data("--\(boundary)--\r\n".utf8))
        return result
    }
}

/// Refusing a redirect hands the 3xx response back to the caller, which reports it as an HTTP error.
private final class SameOriginRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(DeepSeekAPI.allowsRedirect(from: task.originalRequest?.url, to: request.url) ? request : nil)
    }
}

/// Chunked URLSession delegate that streams OS-delivered `Data` buffers directly to `AsyncThrowingStream`.
private final class StreamingSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    final class Entry {
        let continuation: AsyncThrowingStream<Data, Error>.Continuation
        let expectedContentType: String?
        var statusCode: Int?
        var collectingError = false
        var errorBody = Data()
        static let maxErrorBodyBytes = 256 * 1024

        init(continuation: AsyncThrowingStream<Data, Error>.Continuation, expectedContentType: String?) {
            self.continuation = continuation
            self.expectedContentType = expectedContentType
        }
    }

    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]

    func register(_ entry: Entry, for taskIdentifier: Int) {
        lock.lock()
        entries[taskIdentifier] = entry
        lock.unlock()
    }

    func cancel(taskIdentifier: Int) {
        lock.lock()
        entries.removeValue(forKey: taskIdentifier)
        lock.unlock()
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(DeepSeekAPI.allowsRedirect(from: task.originalRequest?.url, to: request.url) ? request : nil)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        guard let http = response as? HTTPURLResponse else {
            lock.lock()
            let entry = entries.removeValue(forKey: dataTask.taskIdentifier)
            lock.unlock()
            entry?.continuation.finish(throwing: APIError(kind: .protocolError, message: "Invalid response"))
            completionHandler(.cancel)
            return
        }

        lock.lock()
        if let entry = entries[dataTask.taskIdentifier] {
            entry.statusCode = http.statusCode
            let okStatus = (200..<300).contains(http.statusCode)
            let okType: Bool
            if let expected = entry.expectedContentType {
                let actual = http.value(forHTTPHeaderField: "Content-Type") ?? ""
                okType = actual.lowercased().contains(expected.lowercased())
            } else {
                okType = true
            }
            if !okStatus || !okType {
                entry.collectingError = true
            }
        }
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        guard let entry = entries[dataTask.taskIdentifier] else {
            lock.unlock()
            return
        }
        if entry.collectingError {
            let room = Entry.maxErrorBodyBytes - entry.errorBody.count
            if room > 0 {
                entry.errorBody.append(data.prefix(room))
            }
            lock.unlock()
            return
        }
        let continuation = entry.continuation
        lock.unlock()
        continuation.yield(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        guard let entry = entries.removeValue(forKey: task.taskIdentifier) else {
            lock.unlock()
            return
        }
        let continuation = entry.continuation
        let collectingError = entry.collectingError
        let errorBody = entry.errorBody
        let statusCode = entry.statusCode ?? 0
        lock.unlock()

        if let error {
            if let urlError = error as? URLError, urlError.code == .cancelled {
                continuation.finish(throwing: CancellationError())
            } else if let urlError = error as? URLError {
                continuation.finish(throwing: APIError(kind: .network, message: urlError.localizedDescription))
            } else {
                continuation.finish(throwing: error)
            }
            return
        }

        if collectingError {
            let is2xx = (200..<300).contains(statusCode)
            let fallback = is2xx ? "" : HTTPURLResponse.localizedString(forStatusCode: statusCode)
            let message = DeepSeekAPI.errorMessage(from: errorBody, fallback: fallback)
            continuation.finish(throwing: APIError(kind: is2xx ? .protocolError : .http, message: message, status: statusCode))
            return
        }

        continuation.finish()
    }
}
