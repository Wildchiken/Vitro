import Foundation
import Observation
import Security
import SwiftUI

enum ThemePreference: String, Codable, CaseIterable, Sendable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

/// User location used for `latest_reminder`. Chinese users pick province/city; others pick a region.
struct UserLocation: Codable, Hashable, Sendable {
    /// ISO 3166-1 alpha-2 region code.
    var region: String
    /// Province code (GB/T 2260, e.g. "110000"), CN only.
    var province: String?
    /// City code, CN only.
    var city: String?
}

/// Human-readable display metadata for model pickers in Chat and Settings.
struct ModelDisplayInfo: Hashable, Sendable {
    let id: String
    let name: String
    let shortName: String
    let subtitle: String
}

/// Named API endpoint configuration with its own Keychain-stored API key, endpoint URL, and default model.
struct APIProfile: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var name: String
    var baseURL: String
    var model: String
    /// nil for profiles saved before this could be chosen: the address decides.
    var kind: APIKind?
    /// Speech model names on OpenAI-compatible services; nil uses the defaults.
    var transcribeModel: String?
    var speechModel: String?

    var resolvedKind: APIKind { kind ?? APIKind.detect(baseURL) }
}

/// Curated system prompt template selectable inside Settings.
struct SystemPromptPreset: Identifiable, Hashable, Sendable {
    var id: String
    var titleKey: String
    var subtitleKey: String
    var prompt: String
}

/// Keychain persistence abstraction for production hardware storage and isolated unit tests.
protocol KeychainStoring: Sendable {
    func get(account: String) -> String?
    @discardableResult
    func set(_ value: String?, account: String) -> OSStatus
}

/// Read/write abstraction over persisted user preferences needed by Core stores and controllers.
@MainActor
protocol SettingsProviding: AnyObject {
    var apiConfig: APIConfig { get }
    var voiceAPIConfig: APIConfig { get }
    /// Whether the active service knows this model name.
    func serves(model: String) -> Bool
    var hasAPIKey: Bool { get }
    var resolvedModel: String { get }
    var thinking: Bool { get }
    var thinkingEffort: ThinkingEffort { get }
    var search: Bool { get }
    var locale: AppLocale { get }
    var location: UserLocation? { get }
    var ttsVoice: TTSVoice { get }
    var customSystemPrompt: String { get }
}

/// Local settings (UserDefaults; the API key lives in the Keychain): API key and endpoint, language,
/// theme, location, read-aloud voice, and the DeepThink / Search toggles.
@MainActor
@Observable
final class AppSettings: SettingsProviding {

    private enum Keys {
        static let apiBaseURL = "chat-demo:api-base-url"
        static let model = "chat-demo:model"
        static let locale = "chat-demo:locale"
        static let location = "chat-demo:location"
        static let theme = "chat-demo:theme-preference"
        static let ttsVoice = "chat-demo:tts-voice"
        static let thinking = "chat-demo:thinking"
        static let thinkingEffort = "chat-demo:thinking-effort"
        static let search = "chat-demo:search"
        static let hasSeenOnboarding = "chat-demo:has-seen-onboarding"
        static let apiKeyAccount = "chat-demo:api-key"
        static let apiProfiles = "chat-demo:api-profiles"
        static let activeProfileId = "chat-demo:active-profile-id"
        static let customSystemPrompt = "chat-demo:system-prompt"
        static let modelCatalog = "vitro:model-catalog"
        static let modelCatalogUpdated = "vitro:model-catalog-updated"
        static let quickPrompts = "vitro:quick-prompts"
        static let showQuickPrompts = "vitro:quick-prompts-enabled"
        static let longImageShowsModelInfo = "vitro:long-image-model-info"
        static let voiceProfileId = "vitro:voice-profile-id"
    }

    static let defaultProfileId = "default"

    static func keychainAccount(for profileId: String) -> String {
        profileId == defaultProfileId ? Keys.apiKeyAccount : "chat-demo:api-key:\(profileId)"
    }

    static func systemPromptPresets(for locale: AppLocale) -> [SystemPromptPreset] {
        let isZh = (locale == .zhCN)
        return [
            SystemPromptPreset(
                id: "default",
                titleKey: "systemPromptPresetDefaultTitle",
                subtitleKey: "systemPromptPresetDefaultDesc",
                prompt: ""
            ),
            SystemPromptPreset(
                id: "concise",
                titleKey: "systemPromptPresetConciseTitle",
                subtitleKey: "systemPromptPresetConciseDesc",
                prompt: isZh
                    ? "请直接切入核心结论，减少寒暄与铺垫。优先使用简短段落或要点列表，必要时先给结论再展开细节。"
                    : "Be direct and concise. Skip filler, lead with the key conclusion, and use brief bullet points where helpful."
            ),
            SystemPromptPreset(
                id: "coder",
                titleKey: "systemPromptPresetCoderTitle",
                subtitleKey: "systemPromptPresetCoderDesc",
                prompt: isZh
                    ? "你是一名资深软件工程师。回答技术问题时先核对边界条件、并发安全与复杂度，给出最小且可维护的代码实现，并在最后简述关键权衡。"
                    : "Act as a senior software engineer. Prioritize correctness, edge cases, concurrency safety, and minimal maintainable code, noting key tradeoffs concisely."
            ),
            SystemPromptPreset(
                id: "translator",
                titleKey: "systemPromptPresetTranslatorTitle",
                subtitleKey: "systemPromptPresetTranslatorDesc",
                prompt: isZh
                    ? "你是一名忠实、克制的双语译者。中英互译时准确保留原文语气、技术术语与格式结构，除非我要求，否则不额外扩写解释。"
                    : "Act as a faithful bilingual translator. Preserve the original tone, technical terminology, and Markdown structure without adding unsolicited commentary."
            ),
            SystemPromptPreset(
                id: "academic",
                titleKey: "systemPromptPresetAcademicTitle",
                subtitleKey: "systemPromptPresetAcademicDesc",
                prompt: isZh
                    ? "请以严谨的分析风格作答：明确界定前提与假设，区分事实依据与推论，使用清晰的逻辑层次进行论证。"
                    : "Adopt an analytical, rigorous style: state assumptions explicitly, separate evidence from inference, and structure arguments clearly."
            )
        ]
    }

    static let presetModels = ChatModel.presets

    static func modelDisplayInfo(for id: String) -> ModelDisplayInfo {
        switch id {
        case "deepseek-flash":
            ModelDisplayInfo(id: id, name: tr("modelFlashName"), shortName: "Flash", subtitle: tr("modelFlashDesc"))
        case "deepseek-v4-pro":
            ModelDisplayInfo(id: id, name: tr("modelProName"), shortName: "V4 Pro", subtitle: tr("modelProDesc"))
        // Older replies keep showing the model they were generated with.
        case "deepseek-chat":
            ModelDisplayInfo(id: id, name: tr("modelChatName"), shortName: "Chat", subtitle: tr("modelChatDesc"))
        case "deepseek-reasoner":
            ModelDisplayInfo(id: id, name: tr("modelReasonerName"), shortName: "Reasoner", subtitle: tr("modelReasonerDesc"))
        default:
            ModelDisplayInfo(id: id, name: id, shortName: customShortModelName(id), subtitle: tr("modelEndpointDesc"))
        }
    }

    private static func customShortModelName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["deepseek-", "DeepSeek-", "DeepSeek "] {
            if trimmed.hasPrefix(prefix) {
                let stripped = String(trimmed.dropFirst(prefix.count))
                if !stripped.isEmpty { return stripped }
            }
        }
        return trimmed
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let keychain: any KeychainStoring
    @ObservationIgnored private var isSwitchingProfile = false

    /// Last Keychain write status (surfaces unexpected OSStatus failures).
    private(set) var lastKeychainStatus: OSStatus = errSecSuccess

    private(set) var profiles: [APIProfile]
    private(set) var activeProfileId: String

    /// Profile used for dictation and read-aloud; nil follows the chat's profile.
    var voiceProfileId: String? {
        didSet { defaults.set(voiceProfileId, forKey: Keys.voiceProfileId) }
    }

    var apiKey: String? {
        didSet {
            guard !isSwitchingProfile else { return }
            lastKeychainStatus = keychain.set(apiKey, account: Self.keychainAccount(for: activeProfileId))
            accountBalance = nil
        }
    }

    var apiBaseURL: String {
        didSet {
            guard !isSwitchingProfile else { return }
            defaults.set(apiBaseURL, forKey: Keys.apiBaseURL)
            if let index = profiles.firstIndex(where: { $0.id == activeProfileId }) {
                // Fix the type before the address that implied it goes away.
                if profiles[index].kind == nil { profiles[index].kind = APIKind.detect(oldValue) == .deepSeek ? nil : APIKind.detect(oldValue) }
                profiles[index].baseURL = apiBaseURL
                persistProfiles()
            }
            accountBalance = nil
        }
    }

    var model: String {
        didSet {
            guard !isSwitchingProfile else { return }
            defaults.set(model, forKey: Keys.model)
            if let index = profiles.firstIndex(where: { $0.id == activeProfileId }) {
                profiles[index].model = model
                persistProfiles()
            }
        }
    }

    var customSystemPrompt: String {
        didSet { defaults.set(customSystemPrompt, forKey: Keys.customSystemPrompt) }
    }

    /// Models the active profile's endpoint reported (`GET /models`), kept per profile across launches so a
    /// newly released model shows up after one refresh without a code change.
    var availableModels: [String] = [] {
        didSet {
            guard !isSwitchingProfile else { return }
            var catalog = Self.decodeCatalog(defaults.data(forKey: Keys.modelCatalog))
            var stamps = Self.decodeStamps(defaults.data(forKey: Keys.modelCatalogUpdated))
            catalog[activeProfileId] = availableModels
            stamps[activeProfileId] = availableModels.isEmpty ? nil : Date()
            defaults.set(try? JSONEncoder().encode(catalog), forKey: Keys.modelCatalog)
            defaults.set(try? JSONEncoder().encode(stamps), forKey: Keys.modelCatalogUpdated)
            availableModelsUpdatedAt = stamps[activeProfileId]
        }
    }
    /// When `availableModels` was last fetched for the active profile.
    private(set) var availableModelsUpdatedAt: Date?

    /// Starter prompts are off by default: the new chat screen is just the mark and a greeting.
    var showQuickPrompts: Bool {
        didSet { defaults.set(showQuickPrompts, forKey: Keys.showQuickPrompts) }
    }

    /// Whether an exported long image names the model(s) that answered.
    var longImageShowsModelInfo: Bool {
        didSet { defaults.set(longImageShowsModelInfo, forKey: Keys.longImageShowsModelInfo) }
    }

    /// Starter prompts shown when `showQuickPrompts` is on. `nil` means the built-in, localized set.
    var customQuickPrompts: [String]? {
        didSet {
            if let customQuickPrompts {
                defaults.set(customQuickPrompts, forKey: Keys.quickPrompts)
            } else {
                defaults.removeObject(forKey: Keys.quickPrompts)
            }
        }
    }

    var quickPrompts: [String] { customQuickPrompts ?? Self.defaultQuickPrompts() }

    @MainActor
    static func defaultQuickPrompts() -> [String] {
        [tr("quickPromptPolish"), tr("quickPromptTranslate"), tr("quickPromptExplain"), tr("quickPromptSummarize")]
    }

    private static func decodeCatalog(_ data: Data?) -> [String: [String]] {
        data.flatMap { try? JSONDecoder().decode([String: [String]].self, from: $0) } ?? [:]
    }

    private static func decodeStamps(_ data: Data?) -> [String: Date] {
        data.flatMap { try? JSONDecoder().decode([String: Date].self, from: $0) } ?? [:]
    }

    private func loadCatalog(for profileId: String) {
        availableModels = Self.decodeCatalog(defaults.data(forKey: Keys.modelCatalog))[profileId] ?? []
        availableModelsUpdatedAt = Self.decodeStamps(defaults.data(forKey: Keys.modelCatalogUpdated))[profileId]
    }
    /// Transient balance info fetched for the currently active API profile.
    var accountBalance: AccountBalance? = nil
    var isLoadingBalance = false

    /// Interface language: the process-wide `L10n.locale` (iOS per-app language).
    var locale: AppLocale {
        get { L10n.locale }
        set { L10n.locale = newValue }
    }

    var theme: ThemePreference {
        didSet { defaults.set(theme.rawValue, forKey: Keys.theme) }
    }

    var location: UserLocation? {
        didSet {
            if let location, let data = try? JSONEncoder().encode(location) {
                defaults.set(data, forKey: Keys.location)
            } else {
                defaults.removeObject(forKey: Keys.location)
            }
        }
    }

    var ttsVoice: TTSVoice {
        didSet { defaults.set(ttsVoice.rawValue, forKey: Keys.ttsVoice) }
    }

    var thinking: Bool {
        didSet { defaults.set(thinking, forKey: Keys.thinking) }
    }

    var thinkingEffort: ThinkingEffort {
        didSet { defaults.set(thinkingEffort.rawValue, forKey: Keys.thinkingEffort) }
    }

    var search: Bool {
        didSet { defaults.set(search, forKey: Keys.search) }
    }

    var hasSeenOnboarding: Bool {
        didSet { defaults.set(hasSeenOnboarding, forKey: Keys.hasSeenOnboarding) }
    }

    init(defaults: UserDefaults = .standard, keychain: any KeychainStoring = SystemKeychainStore()) {
        self.defaults = defaults
        self.keychain = keychain

        let legacyBaseURL = defaults.string(forKey: Keys.apiBaseURL) ?? APIConfig.defaultBaseURL
        let legacyModel = defaults.string(forKey: Keys.model) ?? ChatModel.default

        let decodedProfiles = defaults.data(forKey: Keys.apiProfiles)
            .flatMap { try? JSONDecoder().decode([APIProfile].self, from: $0) }
        let initialProfiles: [APIProfile] = if let decodedProfiles, !decodedProfiles.isEmpty {
            decodedProfiles
        } else {
            [APIProfile(id: Self.defaultProfileId, name: "DeepSeek", baseURL: legacyBaseURL, model: legacyModel)]
        }

        let storedActiveId = defaults.string(forKey: Keys.activeProfileId)
        let selected = initialProfiles.first(where: { $0.id == storedActiveId }) ?? initialProfiles[0]

        self.profiles = initialProfiles
        self.activeProfileId = selected.id
        self.voiceProfileId = defaults.string(forKey: Keys.voiceProfileId)
        self.apiKey = keychain.get(account: Self.keychainAccount(for: selected.id))
        self.apiBaseURL = selected.baseURL
        self.model = selected.model
        self.customSystemPrompt = defaults.string(forKey: Keys.customSystemPrompt) ?? ""
        // The in-app language picker was replaced by the system per-app language setting.
        defaults.removeObject(forKey: Keys.locale)
        theme = defaults.string(forKey: Keys.theme).flatMap(ThemePreference.init(rawValue:)) ?? .system
        location = defaults.data(forKey: Keys.location).flatMap { try? JSONDecoder().decode(UserLocation.self, from: $0) }
        ttsVoice = defaults.string(forKey: Keys.ttsVoice).flatMap(TTSVoice.init(rawValue:)) ?? .stella
        thinking = defaults.bool(forKey: Keys.thinking)
        thinkingEffort = defaults.string(forKey: Keys.thinkingEffort).flatMap(ThinkingEffort.init(rawValue:)) ?? .default
        search = defaults.bool(forKey: Keys.search)
        hasSeenOnboarding = defaults.bool(forKey: Keys.hasSeenOnboarding)
        customQuickPrompts = defaults.stringArray(forKey: Keys.quickPrompts)
        showQuickPrompts = defaults.bool(forKey: Keys.showQuickPrompts)
        longImageShowsModelInfo = defaults.object(forKey: Keys.longImageShowsModelInfo) as? Bool ?? true
        isSwitchingProfile = true
        loadCatalog(for: selected.id)
        isSwitchingProfile = false
    }

    var activeProfile: APIProfile {
        profiles.first(where: { $0.id == activeProfileId }) ?? profiles[0]
    }

    func hasAPIKey(for profileId: String) -> Bool {
        !(keychain.get(account: Self.keychainAccount(for: profileId)) ?? "").isEmpty
    }

    func selectProfile(_ id: String) {
        guard let target = profiles.first(where: { $0.id == id }) else { return }
        isSwitchingProfile = true
        defer { isSwitchingProfile = false }

        activeProfileId = target.id
        defaults.set(target.id, forKey: Keys.activeProfileId)
        apiBaseURL = target.baseURL
        model = target.model
        apiKey = keychain.get(account: Self.keychainAccount(for: target.id))
        loadCatalog(for: target.id)
        accountBalance = nil
        defaults.set(target.baseURL, forKey: Keys.apiBaseURL)
        defaults.set(target.model, forKey: Keys.model)
    }

    @discardableResult
    func addProfile(name: String, baseURL: String, model: String = ChatModel.default, apiKey newKey: String? = nil,
                    kind: APIKind? = nil) -> APIProfile {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBase = trimmedBase.isEmpty ? (kind ?? .deepSeek).defaultBaseURL : trimmedBase
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackModel = kind == .anthropic ? "claude-opus-5-5" : ChatModel.default
        let resolvedModelValue = trimmedModel.isEmpty ? fallbackModel : trimmedModel
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackName = URL(string: resolvedBase)?.host ?? "Profile"
        let profile = APIProfile(
            id: UUID().uuidString.lowercased(),
            name: trimmedName.isEmpty ? fallbackName : trimmedName,
            baseURL: resolvedBase,
            model: resolvedModelValue,
            kind: kind
        )
        profiles.append(profile)
        persistProfiles()

        if let trimmedKey = newKey?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedKey.isEmpty {
            lastKeychainStatus = keychain.set(trimmedKey, account: Self.keychainAccount(for: profile.id))
        }
        selectProfile(profile.id)
        return profile
    }

    func updateProfile(id: String, name: String, baseURL: String? = nil, model: String? = nil) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            profiles[index].name = trimmedName
        }
        if let baseURL {
            profiles[index].baseURL = baseURL
        }
        if let model {
            profiles[index].model = model
        }
        persistProfiles()

        if id == activeProfileId {
            isSwitchingProfile = true
            defer { isSwitchingProfile = false }
            apiBaseURL = profiles[index].baseURL
            thisModelSync(profiles[index].model)
        }
    }

    @discardableResult
    func deleteProfile(_ id: String) -> Bool {
        guard profiles.count > 1,
              let index = profiles.firstIndex(where: { $0.id == id }) else { return false }
        keychain.set(nil, account: Self.keychainAccount(for: id))
        profiles.remove(at: index)
        persistProfiles()
        if voiceProfileId == id { voiceProfileId = nil }
        if activeProfileId == id {
            selectProfile(profiles[0].id)
        }
        return true
    }

    private func thisModelSync(_ value: String) {
        model = value
        defaults.set(apiBaseURL, forKey: Keys.apiBaseURL)
        defaults.set(value, forKey: Keys.model)
    }

    private func persistProfiles() {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Keys.apiProfiles)
        }
    }

    var hasAPIKey: Bool { !(apiKey ?? "").isEmpty }

    /// Model used for new requests; legacy ids saved by older versions resolve to their current replacement.
    var resolvedModel: String {
        ChatModel.canonical(model)
    }

    /// Snapshot used for a single request.
    var apiConfig: APIConfig {
        APIConfig(baseURL: apiBaseURL, apiKey: apiKey ?? "", kind: apiKind,
                  transcribeModel: activeProfile.transcribeModel, speechModel: activeProfile.speechModel)
    }

    /// Switching what the active profile speaks also moves it to that service's address and a model it has.
    func setActiveKind(_ kind: APIKind) {
        guard kind != apiKind, let index = profiles.firstIndex(where: { $0.id == activeProfileId }) else { return }
        profiles[index].kind = kind
        persistProfiles()
        apiBaseURL = kind.defaultBaseURL
        model = kind == .anthropic ? "claude-opus-5-5" : ChatModel.default
        availableModels = []
    }

    /// The profile whose speech settings apply: the one chosen for voice, else the chat's.
    var voiceProfile: APIProfile {
        profiles.first { $0.id == voiceProfileId } ?? activeProfile
    }

    func setSpeechModels(profileId: String, transcribe: String, speech: String) {
        guard let index = profiles.firstIndex(where: { $0.id == profileId }) else { return }
        let transcribe = transcribe.trimmingCharacters(in: .whitespacesAndNewlines)
        let speech = speech.trimmingCharacters(in: .whitespacesAndNewlines)
        profiles[index].transcribeModel = transcribe.isEmpty ? nil : transcribe
        profiles[index].speechModel = speech.isEmpty ? nil : speech
        persistProfiles()
    }

    var apiKind: APIKind { activeProfile.kind ?? APIKind.detect(apiBaseURL) }

    func serves(model name: String) -> Bool {
        if name == resolvedModel || availableModels.contains(name) { return true }
        switch apiKind {
        case .deepSeek: return !name.hasPrefix("claude") && !name.hasPrefix("gpt-")
        case .anthropic: return name.hasPrefix("claude")
        case .openAI: return name.hasPrefix("gpt-") && apiConfig.openAIBase.contains("api.openai.com")
        }
    }

    /// DeepSeek's own model names are offered only to DeepSeek-format services.
    var offeredPresetModels: [String] { apiKind == .deepSeek ? Self.presetModels : [] }

    /// Where recordings and read-aloud text go. A chosen profile without a key fails rather than sending them
    /// to the chat's service.
    var voiceAPIConfig: APIConfig {
        guard let id = voiceProfileId, id != activeProfileId,
              let profile = profiles.first(where: { $0.id == id }) else { return apiConfig }
        let key = keychain.get(account: Self.keychainAccount(for: id)) ?? ""
        return APIConfig(baseURL: profile.baseURL, apiKey: key, kind: profile.resolvedKind,
                         transcribeModel: profile.transcribeModel, speechModel: profile.speechModel)
    }
}

/// Hardware-backed Keychain implementation using `SystemKeychainStore`.
struct SystemKeychainStore: KeychainStoring, Sendable {
    init() {}
    func get(account: String) -> String? { Keychain.get(account: account) }
    @discardableResult
    func set(_ value: String?, account: String) -> OSStatus { Keychain.set(value, account: account) }
}

/// Thread-safe ephemeral Keychain double for automated tests and SwiftUI previews.
final class InMemoryKeychainStore: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    init(_ initial: [String: String] = [:]) {
        self.storage = initial
    }

    func get(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return storage[account]
    }

    @discardableResult
    func set(_ value: String?, account: String) -> OSStatus {
        lock.lock()
        defer { lock.unlock() }
        if let value, !value.isEmpty {
            storage[account] = value
        } else {
            storage.removeValue(forKey: account)
        }
        return errSecSuccess
    }
}

/// Minimal Keychain wrapper for generic passwords (restricted to this device after first unlock).
enum Keychain {
    private static let service = Bundle.main.bundleIdentifier ?? "io.github.wildchiken.vitro"

    static func get(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func set(_ value: String?, account: String) -> OSStatus {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let deleteStatus = SecItemDelete(query as CFDictionary)
        guard let value, !value.isEmpty else {
            return deleteStatus == errSecItemNotFound ? errSecSuccess : deleteStatus
        }
        var attributes = query
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil)
    }
}
