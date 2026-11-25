import Foundation

/// Strings owned by the Speech module. Add keys here (both languages) instead of editing other tables.
extension L10n {
    static let speechZh: [String: String] = [
        // iOS wording instead of the browser one.
        "voiceInputPermissionDenied": "无法使用麦克风，请在系统设置中允许麦克风访问",
        /// Raw server text (e.g. protocol errors) shown as-is.
        "speechRawMessage": "{message}",
        "locationProvinceLabel": "省份/地区",
        "locationCityLabel": "城市",
        "locationCityAll": "不选择城市",
        "locationRegionLabel": "国家或地区",
        "locationSearchPrompt": "搜索国家或地区",
        "locationNoResults": "无匹配结果",
    ]

    static let speechEn: [String: String] = [
        "voiceInputPermissionDenied": "Microphone access is blocked. Please allow it in Settings.",
        "speechRawMessage": "{message}",
        "locationProvinceLabel": "Province/Region",
        "locationCityLabel": "City",
        "locationCityAll": "No city",
        "locationRegionLabel": "Country or Region",
        "locationSearchPrompt": "Search countries or regions",
        "locationNoResults": "No results",
    ]
}
