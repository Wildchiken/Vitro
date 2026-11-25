import Foundation

/// Pure-Swift color token palette shared by UI (`DesignSystem`) and contrast unit tests.
enum DSPalette {
    struct ColorToken: Sendable {
        let light: UInt32
        let dark: UInt32
        let lightHighContrast: UInt32?
        let darkHighContrast: UInt32?
        let lightAlpha: Double
        let darkAlpha: Double

        init(
            light: UInt32,
            dark: UInt32,
            lightHighContrast: UInt32? = nil,
            darkHighContrast: UInt32? = nil,
            lightAlpha: Double = 1,
            darkAlpha: Double = 1
        ) {
            self.light = light
            self.dark = dark
            self.lightHighContrast = lightHighContrast
            self.darkHighContrast = darkHighContrast
            self.lightAlpha = lightAlpha
            self.darkAlpha = darkAlpha
        }
    }

    static let brand = ColorToken(light: 0x4D6BFE, dark: 0x4D6BFE, lightHighContrast: 0x2E4EE8, darkHighContrast: 0x7894FF)
    static let brandText = ColorToken(light: 0x4D6BFE, dark: 0x7896FF, lightHighContrast: 0x2B49DB, darkHighContrast: 0x9DB4FF)
    static let userBubble = ColorToken(light: 0xEFF4FF, dark: 0x2A2D36)
    static let chatBackground = ColorToken(light: 0xFFFFFF, dark: 0x18191D)
    static let sidebarBackground = ColorToken(light: 0xF7F8FA, dark: 0x1D1F26)
    static let sidebarActive = ColorToken(light: 0xEAEFF9, dark: 0x2C2F3A)
    static let elevatedFill = ColorToken(light: 0xFFFFFF, dark: 0x23252C)
    static let composerBackground = ColorToken(light: 0xFFFFFF, dark: 0x24262C)
    static let settingsBackground = ColorToken(light: 0xF5F6F9, dark: 0x121316)
    static let settingsCardFill = ColorToken(light: 0xFFFFFF, dark: 0x1E2026)
    static let primaryText = ColorToken(light: 0x1A1D24, dark: 0xECEEF2)
    static let secondaryText = ColorToken(light: 0x616876, dark: 0x9BA1AE, lightHighContrast: 0x414754, darkHighContrast: 0xC5CBD6)
    static let tertiaryText = ColorToken(light: 0x767D8C, dark: 0x7E8594, lightHighContrast: 0x646B78, darkHighContrast: 0x9BA1AE)
    static let subtleFill = ColorToken(light: 0xF3F4F7, dark: 0x23252D)
    static let inlineCodeFill = ColorToken(light: 0xF0F2F6, dark: 0x2B2E38)
    static let codeBlockBackground = ColorToken(light: 0xF6F7F9, dark: 0x121317)
    static let codeBlockHeader = ColorToken(light: 0xF6F7F9, dark: 0x121317)
    static let hairline = ColorToken(light: 0xE5E8EE, dark: 0x2F323C, lightHighContrast: 0xC4CAD6, darkHighContrast: 0x4B4F5E)
    static let dimmedLine = ColorToken(light: 0xDCDFE6, dark: 0x383C47)
    static let toggleOnFill = ColorToken(light: 0xEBF0FF, dark: 0x222E52)
    static let toggleOnBorder = ColorToken(light: 0x4D6BFE, dark: 0x4D6BFE, lightAlpha: 0.35, darkAlpha: 0.55)
    static let glassTintChip = ColorToken(light: 0x4D6BFE, dark: 0x4D6BFE, lightAlpha: 0.12, darkAlpha: 0.22)
    static let glassIdleChip = ColorToken(light: 0xF2F4F7, dark: 0x30333C)
    static let errorText = ColorToken(light: 0xDC2626, dark: 0xF87171)
    static let errorFill = ColorToken(light: 0xDC2626, dark: 0xF87171, lightAlpha: 0.10, darkAlpha: 0.16)
    static let successText = ColorToken(light: 0x16A34A, dark: 0x4ADE80, lightHighContrast: 0x15803D, darkHighContrast: 0x86EFAC)
    static let successFill = ColorToken(light: 0x16A34A, dark: 0x4ADE80, lightAlpha: 0.12, darkAlpha: 0.16)
}
