import SwiftUI

// MARK: - Streaming reveal
//
// How a streamed answer appears, word by word:
// 1. Words are released at a steady pace instead of in network bursts: about one unit per frame,
//    faster while a backlog builds up. A word still being typed by the model is held back until it ends.
// 2. Each unit fades in over 230 ms (opacity only), drawn in a soft pastel tint taken from a slowly
//    drifting gradient, so colour depends on where the word sits.
// 3. About 0.72 s after a sentence's last unit appears, the sentence settles to the text colour,
//    wiping back from its end to its start with a soft edge.
// 4. A citation chip keeps its place from the start; its favicon flies in from the sources above the
//    answer (see `CitationChip.swift`).

enum StreamRevealTiming {
    static let fadeIn: Double = 0.23
    static let settleDelay: Double = 0.717
    static let settleDuration: Double = 0.15
    /// Speed of the settle wipe, back from the end of a sentence.
    static let wipeCharsPerSecond: Double = 120
    /// Shortest and longest spacing between released units.
    static let fastestInterval: Double = 1.0 / 60
    static let slowestInterval: Double = 1.0 / 15
    /// A backlog longer than this speeds the release up.
    static let backlogTarget: Double = 0.25
}

/// Marks the placeholder of an inline formula that the renderer draws itself.
struct InlineFormulaAttribute: TextAttribute {
    var id: Int
}

/// Transparent stand-ins for inline formulas, by size.
@MainActor
enum FormulaPlaceholder {
    private static var cache: [String: UIImage] = [:]

    static func image(width: CGFloat, height: CGFloat) -> UIImage {
        let size = CGSize(width: max(1, width), height: max(1, height))
        let key = "\(size.width)x\(size.height)"
        if let cached = cache[key] { return cached }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in }
        if cache.count > 64 { cache.removeAll() }
        cache[key] = image
        return image
    }
}

/// Marks a run of text as one reveal unit.
struct RevealUnitAttribute: TextAttribute {
    var index: Int
}

struct RevealUnit: Equatable {
    var characters: Int
    /// Ends with sentence punctuation, so the sentence can settle.
    var endsSentence: Bool
    /// Ends on a boundary, so a later delta cannot extend it.
    var isComplete: Bool
    /// How long the unit animates after its birth, beyond the usual fade (a citation chip's flight).
    var lifetime: Double = 0
    /// The unit's text, for matching sentences while reading aloud.
    var text: String = ""
}

struct RevealClock: Equatable {
    var birth: Double
    var settle: Double = .infinity
    var lifetime: Double = 0
    /// When the tint starts fading in (read-along); before that the unit is drawn in ink.
    var tintFrom: Double = -.infinity

    var settledAt: Double { max(settle + StreamRevealTiming.settleDuration, birth + lifetime) }
}

/// Shared by every text view of one streamed reply, so units of later paragraphs queue behind earlier ones.
@MainActor
final class StreamPacer {
    private var lastBirth: Double = 0
    private var lastArrival: Double = 0
    private var arrivalInterval: Double = StreamRevealTiming.fastestInterval

    /// Records that `count` units arrived now, to spread them over the gap until the next delta.
    func arrived(_ count: Int, at now: Double) {
        guard count > 0 else { return }
        let gap = now - lastArrival
        lastArrival = now
        guard gap > 0, gap < 1 else { return }
        arrivalInterval = arrivalInterval * 0.7 + (gap / Double(count)) * 0.3
    }

    /// Seconds until the last released unit has faded in.
    func remaining(at now: Double) -> Double {
        max(0, lastBirth - now) + StreamRevealTiming.fadeIn
    }

    func nextBirth(at now: Double) -> Double {
        var interval = min(max(arrivalInterval, StreamRevealTiming.fastestInterval), StreamRevealTiming.slowestInterval)
        let backlog = lastBirth - now
        if backlog > StreamRevealTiming.backlogTarget {
            interval *= max(0.15, StreamRevealTiming.backlogTarget / backlog)
        }
        lastBirth = max(now, lastBirth + interval)
        return lastBirth
    }
}

extension EnvironmentValues {
    @Entry var streamPacer: StreamPacer?
}

// MARK: - Read-along

enum ReadAlongTiming {
    /// Each character's tint fades in over this long…
    static let tintIn: Double = 0.25
    /// …sweeping across the sentence at this speed.
    static let sweepCharsPerSecond: Double = 240
}

/// The reply being read aloud: the sentence being spoken, as `ReadAlong.key` letters (nil between sentences).
struct ReadAlongFocus: Equatable {
    var key: String?
}

extension EnvironmentValues {
    @Entry var readAlong: ReadAlongFocus?
}

extension RevealSchedule {
    /// Whether any sentence of these units matches the spoken sentence `key`.
    static func containsSentence(_ units: [RevealUnit], matching key: String) -> Bool {
        var start = 0
        while start < units.count {
            var end = start
            while end < units.count - 1, !units[end].endsSentence { end += 1 }
            if ReadAlong.matches(shown: ReadAlong.key(units[start...end].map(\.text).joined()), spoken: key) {
                return true
            }
            start = end + 1
        }
        return false
    }

    /// Clocks that show every unit, tinting the sentences that match `key`: the tint sweeps in from the start
    /// of a sentence, and a sentence that is no longer read wipes back to ink from its end.
    static func readAlong(_ units: [RevealUnit], key: String?, previous: [RevealClock], now: Double) -> [RevealClock] {
        var clocks = previous.count == units.count
            ? previous
            : units.map { _ in RevealClock(birth: -.infinity, settle: -.infinity) }
        var start = 0
        while start < units.count {
            var end = start
            while end < units.count - 1, !units[end].endsSentence { end += 1 }
            let sentenceKey = ReadAlong.key(units[start...end].map(\.text).joined())
            let read = key.map { ReadAlong.matches(shown: sentenceKey, spoken: $0) } ?? false
            let lit = clocks[start].settle == .infinity
            if read && !lit {
                var chars = 0
                for index in start...end {
                    clocks[index].settle = .infinity
                    clocks[index].tintFrom = now + Double(chars) / ReadAlongTiming.sweepCharsPerSecond
                    chars += units[index].characters
                }
            } else if !read && lit {
                var chars = 0
                for index in stride(from: end, through: start, by: -1) {
                    clocks[index].settle = now + Double(chars) / StreamRevealTiming.wipeCharsPerSecond
                    chars += units[index].characters
                }
            }
            start = end + 1
        }
        return clocks
    }
}

// MARK: - Segmentation

enum RevealSegmenter {
    /// Splits text into reveal units: a word with the spaces after it, or up to two CJK characters
    /// with the punctuation after them.
    static func units(_ text: String) -> [Substring] {
        var result: [Substring] = []
        var start = text.startIndex
        var index = text.startIndex
        var cjkCount = 0
        var inWord = false
        var trailing = false

        func cut(at end: String.Index) {
            if start < end { result.append(text[start..<end]) }
            start = end
            cjkCount = 0
            inWord = false
            trailing = false
        }

        while index < text.endIndex {
            let ch = text[index]
            if ch.isWhitespace || isClosingPunctuation(ch) {
                trailing = true
            } else if isCJK(ch) {
                if trailing || inWord || cjkCount == 2 { cut(at: index) }
                cjkCount += 1
            } else {
                if trailing || cjkCount > 0 { cut(at: index) }
                inWord = true
            }
            index = text.index(after: index)
        }
        cut(at: text.endIndex)
        return result
    }

    static func describe(_ unit: Substring) -> RevealUnit {
        let trimmed = unit.trimmingCharacters(in: .whitespaces)
        let last = unit.last
        let endsSentence = unit.contains("\n") || trimmed.last.map { "。！？!?…".contains($0) } == true
            || (trimmed.last == "." && last.map(\.isWhitespace) == true)
        let isComplete = last.map { $0.isWhitespace || isClosingPunctuation($0) } == true
        return RevealUnit(characters: unit.count, endsSentence: endsSentence, isComplete: isComplete, text: String(unit))
    }

    static func isCJK(_ ch: Character) -> Bool {
        guard let scalar = ch.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x2E80...0x2FDF, 0x3040...0x30FF, 0x3100...0x31FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xAC00...0xD7AF, 0xF900...0xFAFF, 0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    static func isClosingPunctuation(_ ch: Character) -> Bool {
        "，。！？、；：,.!?;:…）)」』】》\"'”’".contains(ch)
    }
}

// MARK: - Scheduling

/// Per-view reveal state: one clock per unit, released through the shared pacer.
struct RevealSchedule: Equatable {
    var clocks: [RevealClock] = []
    /// First unit whose sentence has not been given a settle time yet.
    var openSentenceStart = 0

    /// Releases newly arrived units and settles finished sentences. When `streaming` is false,
    /// everything left is released and the last sentence settles.
    @MainActor
    mutating func sync(_ units: [RevealUnit], streaming: Bool, pacer: StreamPacer, now: Double) {
        if units.count < clocks.count {
            clocks.removeLast(clocks.count - units.count)
            openSentenceStart = min(openSentenceStart, clocks.count)
        }
        var releasable = units.count
        if streaming, let last = units.last, !last.isComplete { releasable -= 1 }
        let fresh = max(0, releasable - clocks.count)
        pacer.arrived(fresh, at: now)
        for _ in 0..<fresh {
            clocks.append(RevealClock(birth: pacer.nextBirth(at: now), lifetime: units[clocks.count].lifetime))
        }

        var index = openSentenceStart
        while index < clocks.count {
            let closesSentence = units[index].endsSentence || (!streaming && index == units.count - 1)
            if closesSentence {
                settle(from: openSentenceStart, through: index, units: units)
                openSentenceStart = index + 1
            }
            index += 1
        }
    }

    private mutating func settle(from start: Int, through end: Int, units: [RevealUnit]) {
        var charsFromEnd = 0
        let base = clocks[end].birth + StreamRevealTiming.settleDelay
        for index in stride(from: end, through: start, by: -1) {
            clocks[index].settle = base + Double(charsFromEnd) / StreamRevealTiming.wipeCharsPerSecond
            charsFromEnd += units[index].characters
        }
    }

    /// When every unit has settled, or nil while some are still waiting.
    var finishedAt: Double? {
        guard openSentenceStart == clocks.count else { return nil }
        return clocks.map(\.settledAt).max() ?? 0
    }
}

// MARK: - Rendering

/// Draws each unit by its clock: hidden before its birth, fading in, tinted, then settling to ink.
struct StreamRevealRenderer: TextRenderer {
    var clocks: [RevealClock]
    var now: Double
    var tinted: Bool
    var palette: [Color]
    /// Citation chip pictures by citation number.
    var chips: [Int: CitationChipArt] = [:]
    /// Inline formulas by `InlineFormulaAttribute.id`, drawn over their placeholders.
    var formulas: [Int: MathSnapshot] = [:]
    /// Where citation favicons take off, in this text's coordinates; nil drops them in from just above.
    var flightStart: CGPoint?

    func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
        var bounds = CGRect.null
        for line in layout { bounds = bounds.union(line.typographicBounds.rect) }
        let tintFill = tinted ? shading(over: bounds) : nil
        let tintRect = Path(bounds.insetBy(dx: -8, dy: -8))

        for line in layout {
            for run in line {
                var opacity = 1.0
                var tint = 0.0
                if let unit = run[RevealUnitAttribute.self] {
                    guard unit.index < clocks.count else { continue }
                    let clock = clocks[unit.index]
                    opacity = Self.clamp((now - clock.birth) / StreamRevealTiming.fadeIn)
                    guard opacity > 0 else { continue }
                    if tinted {
                        let settled = Self.clamp((now - clock.settle) / StreamRevealTiming.settleDuration)
                        tint = 1 - settled * settled * (3 - 2 * settled)
                        if clock.tintFrom.isFinite {
                            tint *= Self.clamp((now - clock.tintFrom) / ReadAlongTiming.tintIn)
                        }
                    }
                }

                if let chip = run[CitationChipAttribute.self], let art = chips[chip.index],
                   let unit = run[RevealUnitAttribute.self], unit.index < clocks.count {
                    drawChip(art, run: run, baseline: line.origin.y, age: now - clocks[unit.index].birth, in: ctx)
                    continue
                }

                let formula = run[InlineFormulaAttribute.self].flatMap { formulas[$0.id] }
                let paint: (inout GraphicsContext) -> Void = { target in
                    if let formula {
                        target.draw(Image(uiImage: formula.image), in: CGRect(
                            x: run.typographicBounds.rect.minX,
                            y: line.origin.y - formula.baselineOffset - formula.size.height,
                            width: formula.size.width,
                            height: formula.size.height
                        ))
                    } else {
                        target.draw(run)
                    }
                }
                if opacity >= 1 && tint <= 0 {
                    paint(&ctx)
                    continue
                }
                var layer = ctx
                layer.opacity = opacity
                if tint > 0, let tintFill {
                    layer.drawLayer { inner in
                        paint(&inner)
                        inner.blendMode = .sourceAtop
                        inner.opacity = tint
                        inner.fill(tintRect, with: tintFill)
                    }
                } else {
                    paint(&layer)
                }
            }
        }
    }

    /// A repeating pastel gradient, tilted so lines differ, drifting slowly along its axis.
    private func shading(over bounds: CGRect) -> GraphicsContext.Shading {
        let cycle: CGFloat = 520
        let drift = CGFloat((now * 18).truncatingRemainder(dividingBy: Double(cycle)))
        let origin = CGPoint(x: bounds.minX - drift, y: bounds.minY)
        let axis = CGVector(dx: cycle, dy: cycle * 0.32)
        return .linearGradient(
            Gradient(colors: palette + [palette[0]]),
            startPoint: origin,
            endPoint: CGPoint(x: origin.x + axis.dx, y: origin.y + axis.dy),
            options: .repeat
        )
    }

    /// A citation chip by its age: the favicon flies in and lands, then the capsule and the name fade in.
    private func drawChip(_ art: CitationChipArt, run: Text.Layout.Run, baseline: CGFloat, age: Double, in ctx: GraphicsContext) {
        let rect = CGRect(
            x: run.typographicBounds.rect.minX,
            y: baseline - art.baselineOffset - art.size.height,
            width: art.size.width,
            height: art.size.height
        )
        if age >= CitationChipTiming.total {
            ctx.draw(Image(uiImage: art.full), in: rect)
            return
        }

        let landed = age - CitationChipTiming.flight - CitationChipTiming.landPause
        if landed > 0 {
            var layer = ctx
            layer.opacity = Self.clamp(landed / CitationChipTiming.backgroundFade)
            layer.draw(Image(uiImage: art.background), in: rect)
            let label = Self.clamp(landed / CitationChipTiming.labelFade)
            layer.opacity = 1 - (1 - label) * (1 - label)
            layer.draw(Image(uiImage: art.label), in: rect)
        }

        let target = CGPoint(x: rect.minX + art.iconFrame.midX, y: rect.minY + art.iconFrame.midY)
        let start = Self.clampedFlightStart(flightStart, target: target)
        let progress = Self.clamp(age / CitationChipTiming.flight)
        let eased = CGFloat(CitationChipTiming.flightCurve.value(at: progress))
        let center = CGPoint(x: start.x + (target.x - start.x) * eased, y: start.y + (target.y - start.y) * eased)
        let scale = CitationChipTiming.startScale + (1 - CitationChipTiming.startScale) * eased
        let side = art.iconFrame.width * scale
        var dot = ctx
        dot.opacity = Self.clamp(age / 0.08)
        dot.draw(
            Image(uiImage: art.icon),
            in: CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side)
        )
    }

    /// A take-off point far away (off screen after scrolling, or many lines up) would streak across the
    /// text, so the flight starts no farther than `CitationChipTiming.maxDistance` along the same line.
    static func clampedFlightStart(_ start: CGPoint?, target: CGPoint) -> CGPoint {
        guard let start else { return CGPoint(x: target.x, y: target.y - 28) }
        let dx = start.x - target.x
        let dy = start.y - target.y
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance > CitationChipTiming.maxDistance else { return start }
        let scale = CitationChipTiming.maxDistance / distance
        return CGPoint(x: target.x + dx * scale, y: target.y + dy * scale)
    }

    static func clamp(_ value: Double) -> Double { min(1, max(0, value)) }

    /// Tints around the brand blue: blue, indigo, azure, lilac, teal. Soft enough to read as "not yet final" on
    /// either background, and of a piece with the accent colour.
    static func palette(isDark: Bool) -> [Color] {
        let hex: [UInt32] = isDark
            ? [0x9DAEFF, 0xB9A8F6, 0x8FC4F4, 0xCDB4F0, 0x8ED3DE]
            : [0x5E76EA, 0x7F6CD8, 0x3F8DD3, 0x9877CC, 0x3C9DB0]
        return hex.map { value in
            Color(
                red: Double((value >> 16) & 0xFF) / 255,
                green: Double((value >> 8) & 0xFF) / 255,
                blue: Double(value & 0xFF) / 255
            )
        }
    }
}
