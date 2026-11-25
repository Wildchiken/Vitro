import Foundation

/// Parsed app deep-link routes for `vitro://` (with legacy `deepseekchat://` compatibility).
enum DeepLink: Equatable, Sendable {
    case newChat(prompt: String?, thinking: Bool?, search: Bool?, startVoice: Bool = false)
    case openSession(id: String, messageId: String?)
    case openSettings
    case share(handoffId: String)

    static let scheme = "vitro"
    static let supportedSchemes: Set<String> = ["vitro", "deepseekchat"]

    static func parse(_ url: URL) -> DeepLink? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let rawScheme = components.scheme?.lowercased(),
              supportedSchemes.contains(rawScheme) else {
            return nil
        }

        let host = (components.host ?? "").lowercased()
        let queryItems = components.queryItems ?? []

        func queryValue(_ name: String) -> String? {
            let value = queryItems.first { $0.name.lowercased() == name }?.value
            let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (trimmed?.isEmpty == false) ? trimmed : nil
        }

        func boolValue(_ name: String) -> Bool? {
            guard let raw = queryValue(name)?.lowercased() else { return nil }
            switch raw {
            case "1", "true", "yes", "on": return true
            case "0", "false", "no", "off": return false
            default: return nil
            }
        }

        switch host {
        case "new":
            return .newChat(
                prompt: queryValue("prompt"),
                thinking: boolValue("thinking"),
                search: boolValue("search"),
                startVoice: boolValue("voice") ?? false
            )
        case "session":
            let pathId = components.path
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedId = !pathId.isEmpty ? pathId : (queryValue("id") ?? "")
            guard !resolvedId.isEmpty else { return nil }
            return .openSession(id: resolvedId, messageId: queryValue("message"))
        case "share":
            let pathId = components.path
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedId = !pathId.isEmpty ? pathId : (queryValue("id") ?? "")
            guard !resolvedId.isEmpty else { return nil }
            return .share(handoffId: resolvedId)
        case "settings":
            return .openSettings
        default:
            return nil
        }
    }
}
