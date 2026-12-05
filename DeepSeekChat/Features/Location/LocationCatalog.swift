import Foundation

/// Location options for `latest_reminder` (port of `services/location.ts`).
/// Raw data lives in `LocationData.swift`, generated from the web demo's `locationData.ts`.
enum LocationCatalog {
    struct City: Identifiable, Hashable, Sendable {
        let code: String
        let name: String
        var id: String { code }
    }

    struct Province: Identifiable, Hashable, Sendable {
        let code: String
        let name: String
        let cities: [City]
        var id: String { code }
    }

    /// Mainland China, Hong Kong, Macao and Taiwan provinces with their cities, in data order.
    static let provinces: [Province] = {
        let cities = parsePairs(citySource)
        return parsePairs(provinceSource).map { code, name in
            let prefix = code.prefix(2)
            return Province(
                code: code, name: name,
                cities: cities.filter { $0.code.hasPrefix(prefix) }.map { City(code: $0.code, name: $0.name) }
            )
        }
    }()

    /// ISO 3166-1 alpha-2 codes offered in the region picker.
    static let regionCodes: [String] = regionSource.split(separator: " ").map(String.init)

    private static let regionSet = Set(regionCodes)
    private static let provinceIndex: [String: Province] = Dictionary(
        provinces.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first }
    )

    static func province(_ code: String?) -> Province? {
        code.flatMap { provinceIndex[$0] }
    }


    /// Localized region name; unknown codes give "" (like `getRegionName`).
    static func regionName(_ code: String, locale: AppLocale) -> String {
        guard regionSet.contains(code) else { return "" }
        let overrides = locale == .zhCN ? regionNameOverridesZh : regionNameOverridesEn
        if let name = overrides[code] { return name }
        return locale.foundationLocale.localizedString(forRegionCode: code) ?? code
    }

    /// Validates a stored location (port of `normalizeLocation`): unknown codes or a city
    /// without a province give `nil`; non-CN regions drop province/city.
    static func normalize(_ location: UserLocation?) -> UserLocation? {
        guard let location, regionSet.contains(location.region) else { return nil }
        guard location.region == "CN" else { return UserLocation(region: location.region) }
        guard let provinceCode = location.province else {
            return location.city == nil ? UserLocation(region: "CN") : nil
        }
        guard let province = provinceIndex[provinceCode] else { return nil }
        guard let cityCode = location.city else {
            return UserLocation(region: "CN", province: province.code)
        }
        guard let city = province.cities.first(where: { $0.code == cityCode }) else { return nil }
        return UserLocation(region: "CN", province: province.code, city: city.code)
    }

    /// `normalize` plus the picker-mode rule applied when the web demo loads settings
    /// (`initialLocation` in settings.ts): the China picker only keeps CN locations with a
    /// province; the region picker keeps only the region.
    static func sanitize(_ location: UserLocation?, chinaPicker: Bool = usesChinaPicker) -> UserLocation? {
        guard let location = normalize(location) else { return nil }
        if chinaPicker {
            return location.region == "CN" && location.province != nil ? location : nil
        }
        return UserLocation(region: location.region)
    }

    /// Name used in `latest_reminder` (port of `locationName` in latestReminder.ts):
    /// Chinese UI with a CN location gives city → province → "中国"; otherwise the region name.
    static func displayName(_ location: UserLocation?, locale: AppLocale) -> String {
        guard let location else { return "" }
        if location.region == "CN" && locale == .zhCN {
            let province = province(location.province)
            let city = province?.cities.first { $0.code == location.city }
            return city?.name ?? province?.name ?? regionName("CN", locale: locale)
        }
        return regionName(location.region, locale: locale)
    }

    /// The picker follows the DEVICE language (zh*), not the in-app language (`isChineseBrowser`).
    static var usesChinaPicker: Bool {
        (Locale.preferredLanguages.first ?? "zh").lowercased().hasPrefix("zh")
    }

    /// Regions sorted by their localized name in the given UI language.
    static func sortedRegions(locale: AppLocale) -> [(code: String, name: String)] {
        let foundationLocale = locale.foundationLocale
        return regionCodes
            .map { (code: $0, name: regionName($0, locale: locale)) }
            .sorted { $0.name.compare($1.name, options: [.caseInsensitive], range: nil, locale: foundationLocale) == .orderedAscending }
    }

    private static func parsePairs(_ source: String) -> [(code: String, name: String)] {
        source.split(separator: "|").compactMap { pair in
            guard let colon = pair.firstIndex(of: ":") else { return nil }
            let code = pair[..<colon].trimmingCharacters(in: .whitespacesAndNewlines)
            let name = pair[pair.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
            return (code: code, name: name)
        }
    }
}

/// `latest_reminder`: five fields agreed with the model, joined by ",".
enum LatestReminder {
    /// "YYYY-MM-DD,<weekday in locale>,<location name>,Web,<latestReminderLanguage>".
    /// Date and weekday use the device's local time zone. "Web" is kept verbatim for server compatibility.
    static func make(locale: AppLocale, location: UserLocation?, now: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let parts = calendar.dateComponents([.year, .month, .day], from: now)
        let date = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)

        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = locale.foundationLocale
        formatter.timeZone = .current
        formatter.dateFormat = "EEEE"
        let weekday = formatter.string(from: now)

        return [
            date,
            weekday,
            LocationCatalog.displayName(LocationCatalog.sanitize(location), locale: locale),
            "Web",
            L10n.t("latestReminderLanguage", locale: locale),
        ].joined(separator: ",")
    }

    /// `stored` with the place of `current`. An earlier round's reminder is replayed with today's setting, so a
    /// location that was cleared or changed is not sent again. The place may itself contain commas.
    static func replacingPlace(in stored: String, with current: String) -> String {
        let old = stored.split(separator: ",", omittingEmptySubsequences: false)
        let new = current.split(separator: ",", omittingEmptySubsequences: false)
        guard old.count >= 5, new.count >= 5 else { return current }
        return (old[0..<2] + new[2..<(new.count - 2)] + old.suffix(2)).joined(separator: ",")
    }
}
