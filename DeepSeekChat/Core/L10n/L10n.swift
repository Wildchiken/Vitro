import Foundation

/// Interface language. Raw values match the web reference (`zh-CN` / `en-US`).
enum AppLocale: String, CaseIterable, Codable, Sendable, Identifiable {
    case zhCN = "zh-CN"
    case enUS = "en-US"

    var id: String { rawValue }

    /// Foundation locale used for date / weekday / region formatting.
    var foundationLocale: Locale { Locale(identifier: self == .zhCN ? "zh_CN" : "en_US") }

    static var systemDefault: AppLocale {
        let preferred = Locale.preferredLanguages.first?.lowercased() ?? "zh"
        return preferred.hasPrefix("zh") ? .zhCN : .enUS
    }

    /// Language iOS picked for this app: honours Settings › Apps › Vitro › Language
    /// (the bundle ships `en.lproj` and `zh-Hans.lproj`), falling back to the device language.
    static var current: AppLocale {
        if let localization = Bundle.main.preferredLocalizations.first,
           Bundle.main.localizations.contains(where: { $0.hasPrefix("zh") }) {
            return localization.lowercased().hasPrefix("zh") ? .zhCN : .enUS
        }
        return systemDefault
    }
}

/// A translatable message that can be stored and rendered later in the current language
/// (mirrors `TranslationMessage` in the web reference).
struct LocalMessage: Codable, Hashable, Sendable {
    var key: String
    var params: [String: String]? = nil

    init(_ key: String, _ params: [String: String]? = nil) {
        self.key = key
        self.params = params
    }

    @MainActor var text: String { L10n.t(key, params ?? [:]) }
}

/// String lookup from in-code dictionaries. The language itself comes from iOS (`AppLocale.current`).
enum L10n {
    /// Lookup order: iOS app strings, feature-module strings, then the strings ported from the web.
    private static let zhTables: [[String: String]] = [appZh, markdownZh, historyZh, speechZh, baseZh]
    private static let enTables: [[String: String]] = [appEn, markdownEn, historyEn, speechEn, baseEn]

    static func has(_ key: String) -> Bool {
        zhTables.contains { $0[key] != nil }
    }

    static func raw(_ key: String, locale: AppLocale) -> String? {
        for table in locale == .zhCN ? zhTables : enTables {
            if let value = table[key] { return value }
        }
        return nil
    }

    /// Translate `key` in the given locale, substituting `{name}` placeholders.
    static func t(_ key: String, _ params: [String: String] = [:], locale: AppLocale) -> String {
        var text = raw(key, locale: locale) ?? key
        for (name, value) in params {
            text = text.replacingOccurrences(of: "{\(name)}", with: value)
        }
        return text
    }

    /// "just now", "5 minutes ago", "yesterday" in the interface language. Formatting with no locale follows
    /// the device's region settings, which put English words inside Chinese sentences.
    static func timeAgo(_ date: Date, now: Date = Date(), locale: AppLocale) -> String {
        // Under a minute Foundation says "now" / "现在", and "现在更新" reads as "update now".
        guard now.timeIntervalSince(date) >= 60 else { return t("justNow", locale: locale) }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale.foundationLocale
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// Interface language for the whole process. It follows the iOS per-app language setting, and iOS
    /// relaunches the app when that changes, so it never changes under a running UI. Previews assign it.
    @MainActor static var locale: AppLocale = .current

    /// Translate in the current interface language.
    @MainActor
    static func t(_ key: String, _ params: [String: String] = [:]) -> String {
        t(key, params, locale: locale)
    }

    @MainActor
    static func t(_ key: String, count: Int) -> String {
        t(key, ["count": String(count)])
    }
}

/// Short global alias used throughout the UI.
@MainActor
func tr(_ key: String, _ params: [String: String] = [:]) -> String {
    L10n.t(key, params)
}
