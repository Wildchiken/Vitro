import Foundation

/// Pure-Foundation typography helpers for inline citations and zero-jump KaTeX placeholders.
enum CitationTypography {
    private static let tightPunctuationScalars: Set<UnicodeScalar> = Set(
        "，。、；：！？…—）】》」』”’·,.;:!?) ]}".unicodeScalars
    )

    /// Returns `false` when the following text starts with whitespace or tight CJK/Western punctuation
    /// so superscript/capsule citations sit directly against trailing commas or periods (`[1]，其中`).
    static func needsTrailingSpace(before nextText: String) -> Bool {
        guard let firstScalar = nextText.unicodeScalars.first else { return false }
        if CharacterSet.whitespacesAndNewlines.contains(firstScalar) { return false }
        if tightPunctuationScalars.contains(firstScalar) { return false }
        return true
    }
}

enum MathPlaceholderMetrics {
    struct Footprint: Equatable, Sendable {
        var width: Double
        var height: Double
        var baselineOffset: Double
    }

    private static let relationCommands: Set<String> = [
        "pm", "mp", "times", "cdot", "div", "ast", "star", "circ", "bullet",
        "approx", "equiv", "simeq", "cong", "sim", "le", "ge", "leq", "geq",
        "ll", "gg", "neq", "ne", "in", "notin", "subset", "subseteq", "supset",
        "supseteq", "to", "rightarrow", "leftarrow", "leftrightarrow", "Rightarrow",
        "Leftarrow", "Leftrightarrow", "mapsto", "implies", "iff"
    ]

    private static let wideCommands: Set<String> = [
        "sum", "int", "iint", "iiint", "oint", "prod", "coprod", "bigcup",
        "bigcap", "infty", "partial", "nabla", "forall", "exists"
    ]

    private static let operatorCommands: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan",
        "sinh", "cosh", "tanh", "log", "ln", "lg", "exp", "lim", "limsup",
        "liminf", "sup", "inf", "max", "min", "arg", "det", "dim", "gcd", "deg",
        "Pr", "mod", "bmod", "pmod"
    ]

    private static let wrapperCommands: Set<String> = [
        "text", "textrm", "textbf", "textit", "mathrm", "mathbf", "mathit",
        "mathcal", "mathbb", "mathfrak", "mathsf", "mathtt", "operatorname",
        "boldsymbol", "hat", "bar", "tilde", "vec", "dot", "ddot", "overline",
        "underline", "widehat", "widetilde"
    ]

    /// Conservative inline footprint matching KaTeX visual widths (slightly wider rather than narrower)
    /// so replacing placeholders with snapshots avoids downward paragraph re-wrapping.
    static func inlineFootprint(latex: String, fontSize: Double) -> Footprint {
        let units = measureUnits(in: latex)
        let rawWidth = max(1.15, units) * fontSize * 0.68 + 8.0
        let clampedWidth = max(fontSize * 0.95, min(fontSize * 14.0, rawWidth))
        let width = ceil(clampedWidth / 2.0) * 2.0
        let height = max(16.0, ceil(fontSize * 1.24))
        let baselineOffset = -round(fontSize * 0.20)
        return Footprint(width: width, height: height, baselineOffset: baselineOffset)
    }

    private static func measureUnits(in tex: String, scale: Double = 1.0) -> Double {
        var total = 0.0
        var i = tex.startIndex

        func skipWhitespace() {
            while i < tex.endIndex, tex[i].isWhitespace {
                i = tex.index(after: i)
            }
        }

        func readGroupOrToken() -> String {
            skipWhitespace()
            guard i < tex.endIndex else { return "" }
            if tex[i] == "{" {
                var depth = 0
                let start = tex.index(after: i)
                var cur = i
                while cur < tex.endIndex {
                    if tex[cur] == "\\" {
                        let next = tex.index(after: cur)
                        cur = next < tex.endIndex ? tex.index(after: next) : tex.endIndex
                        continue
                    }
                    if tex[cur] == "{" { depth += 1 }
                    else if tex[cur] == "}" {
                        depth -= 1
                        if depth == 0 {
                            let inner = String(tex[start..<cur])
                            i = tex.index(after: cur)
                            return inner
                        }
                    }
                    cur = tex.index(after: cur)
                }
                i = tex.endIndex
                return String(tex[start..<tex.endIndex])
            }
            if tex[i] == "\\" {
                let start = i
                var cur = tex.index(after: i)
                while cur < tex.endIndex, tex[cur].isLetter {
                    cur = tex.index(after: cur)
                }
                if cur == tex.index(after: i), cur < tex.endIndex {
                    cur = tex.index(after: cur)
                }
                i = cur
                return String(tex[start..<cur])
            }
            let ch = String(tex[i])
            i = tex.index(after: i)
            return ch
        }

        while i < tex.endIndex {
            let ch = tex[i]
            if ch.isWhitespace {
                i = tex.index(after: i)
                continue
            }
            if ch == "\\" {
                let next = tex.index(after: i)
                if next < tex.endIndex, tex[next].isLetter {
                    var end = next
                    while end < tex.endIndex, tex[end].isLetter {
                        end = tex.index(after: end)
                    }
                    let cmd = String(tex[next..<end])
                    i = end
                    switch cmd {
                    case "frac", "dfrac", "tfrac":
                        let num = readGroupOrToken()
                        let den = readGroupOrToken()
                        let fracUnits = max(measureUnits(in: num, scale: 0.78), measureUnits(in: den, scale: 0.78))
                        total += max(1.1, fracUnits) + 0.55
                    case "sqrt":
                        if i < tex.endIndex, tex[i] == "[" {
                            while i < tex.endIndex, tex[i] != "]" { i = tex.index(after: i) }
                            if i < tex.endIndex { i = tex.index(after: i) }
                        }
                        let body = readGroupOrToken()
                        total += 1.15 + measureUnits(in: body, scale: scale)
                    case "left", "right", "quad", "qquad":
                        total += (cmd == "quad" ? 1.0 : (cmd == "qquad" ? 2.0 : 0.45)) * scale
                    case _ where wrapperCommands.contains(cmd):
                        let body = readGroupOrToken()
                        total += measureUnits(in: body, scale: scale)
                    case _ where relationCommands.contains(cmd):
                        total += 1.60 * scale
                    case _ where wideCommands.contains(cmd):
                        total += 1.30 * scale
                    case _ where operatorCommands.contains(cmd):
                        total += (Double(cmd.count) * 0.72 + 0.35) * scale
                    default:
                        total += 1.0 * scale
                    }
                    continue
                }
                i = next < tex.endIndex ? tex.index(after: next) : tex.endIndex
                total += 0.65 * scale
                continue
            }
            if ch == "^" || ch == "_" {
                i = tex.index(after: i)
                let sub = readGroupOrToken()
                let subUnits = max(0.68, measureUnits(in: sub, scale: scale * 0.72))
                total += subUnits
                continue
            }
            if ch == "{" || ch == "}" {
                i = tex.index(after: i)
                continue
            }
            let charWidth: Double = switch ch {
            case "=", "+", "-", "<", ">", "≈", "≤", "≥", "×", "÷": 1.60
            case "m", "w", "M", "W", "G", "O", "Q", "D", "H", "N", "U": 1.18
            case "i", "l", "1", "j", "|", ".", ",", ":", ";", "'": 0.58
            default: ch.isASCII ? 0.92 : 1.45
            }
            total += charWidth * scale
            i = tex.index(after: i)
        }
        return total
    }
}

/// Column widths for Markdown tables, after the browser's automatic table layout: a table shares the screen and
/// wraps text inside its columns, and only one whose words cannot fit that way scrolls sideways.
enum TableColumnSizing {
    /// - Parameters:
    ///   - minimum: the narrowest each column should get before the table scrolls instead.
    ///   - ideal: each column's width with every cell on one line.
    ///   - available: the width to fill.
    ///   - shrinksToFit: for a still picture, which cannot scroll: columns give up the same share of their minimum.
    /// - Returns: widths adding up to `available`, or the minimums when even those do not fit.
    static func widths(
        minimum: [Double], ideal: [Double], available: Double, shrinksToFit: Bool = false
    ) -> [Double] {
        let floors = zip(minimum, ideal).map { min($0, $1) }
        let idealTotal = ideal.reduce(0, +)
        guard available.isFinite, idealTotal > 0 else { return ideal }
        if idealTotal <= available {
            return ideal.map { $0 * available / idealTotal }
        }
        let floorTotal = floors.reduce(0, +)
        guard floorTotal < available else {
            return shrinksToFit ? floors.map { $0 * available / floorTotal } : floors
        }
        // Hand the spare room to the columns in proportion to how far each one is squeezed.
        let share = (available - floorTotal) / (idealTotal - floorTotal)
        return zip(floors, ideal).map { floor, ideal in floor + (ideal - floor) * share }
    }

    /// The stretches of a cell's text that a line should not break: words, and single CJK characters.
    static func unbreakableRuns(in text: String) -> [Range<String.Index>] {
        var runs: [Range<String.Index>] = []
        var wordStart: String.Index?
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let character = text[index]
            let standsAlone = breaksAnywhere(character)
            if character.isWhitespace || standsAlone {
                if let start = wordStart { runs.append(start..<index) }
                wordStart = nil
                if standsAlone { runs.append(index..<next) }
            } else if wordStart == nil {
                wordStart = index
            }
            index = next
        }
        if let start = wordStart { runs.append(start..<text.endIndex) }
        return runs
    }

    private static func breaksAnywhere(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF00...0xFFEF, 0x20000...0x3FFFF: return true
        default: return false
        }
    }
}
