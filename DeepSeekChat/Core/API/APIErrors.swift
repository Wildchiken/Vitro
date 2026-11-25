import Foundation

enum APIErrorKind: String, Codable, Sendable {
    /// Non-2xx response.
    case http
    /// Error frame inside the stream (e.g. generation timeout), then the connection closes.
    case stream
    /// The request never reached the server (offline, TLS, DNS...).
    case network
    /// The stream ended before message_stop.
    case interrupted
    /// The response did not follow the protocol (e.g. not SSE).
    case protocolError = "protocol"
    /// Attachment upload before sending failed; the request was never sent.
    case upload
}

struct APIError: Error, LocalizedError, Sendable {
    var kind: APIErrorKind
    var message: String
    var status: Int?

    var errorDescription: String? { message }
}

/// Unified failure classification. Callers pick their own copy per scenario
/// (e.g. insufficient balance is phrased differently for replies, uploads and read-aloud).
enum APIErrorCondition: Sendable {
    case unauthorized, insufficientBalance, tooLarge, rateLimited, serverBusy, network, other

    static func classify(status: Int?) -> APIErrorCondition {
        switch status {
        case 401: .unauthorized
        case 402: .insufficientBalance
        case 413: .tooLarge
        case 429: .rateLimited
        case let s? where s >= 500: .serverBusy
        default: .other
        }
    }

    static func classify(_ error: Error) -> APIErrorCondition {
        guard let error = error as? APIError else { return .other }
        guard let status = error.status else { return error.kind == .network ? .network : .other }
        return classify(status: status)
    }
}

enum APIErrors {
    /// Retrying may succeed: network, rate limit, server busy. Auth / parameter errors won't.
    static func isRetryable(_ error: Error) -> Bool {
        guard error is APIError else { return true }
        switch APIErrorCondition.classify(error) {
        case .network, .rateLimited, .serverBusy: return true
        default: return false
        }
    }

    enum FileErrorCode { case fileIdMissing, fileDataMissing, invalidFileId }

    /// Only the "attachment file_id invalid" family of 400s; re-uploading the local original heals them.
    static func fileErrorCode(_ error: Error) -> FileErrorCode? {
        guard let error = error as? APIError, error.status == 400 else { return nil }
        let m = error.message
        if m.range(of: "file_ids do not exist or are not created under your account", options: .caseInsensitive) != nil {
            return .fileIdMissing
        }
        if m.range(of: "file data not found for file_id", options: .caseInsensitive) != nil {
            return .fileDataMissing
        }
        if m.range(of: #"\.source\.file_id: invalid file_id"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return .invalidFileId
        }
        return nil
    }

    /// Server file ids mentioned in an error message.
    static func extractFileIds(_ message: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"file-api-[\w-]+"#) else { return [] }
        let range = NSRange(message.startIndex..., in: message)
        var seen = Set<String>()
        return regex.matches(in: message, range: range).compactMap {
            guard let r = Range($0.range, in: message) else { return nil }
            let id = String(message[r])
            return seen.insert(id).inserted ? id : nil
        }
    }

    enum UploadErrorCode { case fileCountLimit, storageLimit, parseFailed }

    struct UploadErrorInfo {
        var code: UploadErrorCode
        var limit: String?
    }

    /// Recognises Files API upload 400s.
    static func uploadErrorInfo(_ error: Error) -> UploadErrorInfo? {
        guard let error = error as? APIError, error.status == 400 else { return nil }
        let m = error.message
        if let limit = firstMatch(#"User file count limit exceeded.*?limit (\d+)"#, in: m) {
            return UploadErrorInfo(code: .fileCountLimit, limit: limit)
        }
        if let limit = firstMatch(#"User storage quota exceeded.*?limit ([\d.]+) GB"#, in: m) {
            return UploadErrorInfo(code: .storageLimit, limit: limit)
        }
        let parsePatterns = [
            #"You have uploaded an (unsupported|invalid) (file|image)"#,
            #"The image is too large to process"#,
            #"password-protected"#,
            #"Failed to recognize the file"#,
        ]
        if parsePatterns.contains(where: { m.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }) {
            return UploadErrorInfo(code: .parseFailed)
        }
        return nil
    }

    /// Message shown on an attachment card when upload fails.
    static func describeUploadError(_ error: Error) -> LocalMessage {
        if APIErrorCondition.classify(error) == .serverBusy { return LocalMessage("uploadServerBusy") }
        if uploadErrorInfo(error)?.code == .parseFailed { return LocalMessage("uploadParseFailed") }
        return LocalMessage("uploadFileStatusFailed")
    }

    /// Quota failures get an extra toast that links to the delete-file docs.
    static func describeUploadQuota(_ error: Error) -> LocalMessage? {
        guard let info = uploadErrorInfo(error) else { return nil }
        switch info.code {
        case .fileCountLimit: return LocalMessage("uploadFileCountLimit", ["limit": info.limit ?? ""])
        case .storageLimit: return LocalMessage("uploadStorageLimit", ["limit": info.limit ?? ""])
        case .parseFailed: return nil
        }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }
}
