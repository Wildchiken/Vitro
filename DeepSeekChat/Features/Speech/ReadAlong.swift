import Foundation

// MARK: - Read-along
//
// Read aloud gets one stream of audio for the whole reply, with no word timings. To show which sentence is
// being read, the text is split into sentences, each given an estimated length from its characters, and the
// estimate is pulled onto the pauses the voice makes between sentences, found in the audio as it arrives.
// The answer on screen matches sentences by their letters and digits, so Markdown marks do not matter.

enum ReadAlong {
    /// Letters and digits only, lowercased: the same sentence in Markdown source and in rendered text.
    static func key(_ text: some StringProtocol) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter {
            CharacterSet.alphanumerics.contains($0)
        }))
    }

    /// Whether a sentence on screen is the one being read. Either may be cut differently (a list item, a
    /// citation), so a long enough overlap counts.
    static func matches(shown: String, spoken: String) -> Bool {
        guard !shown.isEmpty, !spoken.isEmpty else { return false }
        if shown == spoken { return true }
        guard min(shown.count, spoken.count) >= 8 else { return false }
        return shown.contains(spoken) || spoken.contains(shown)
    }

    /// Sentences of the spoken text, with Markdown link targets, code fences and HTML-ish marks removed.
    static func sentences(_ text: String) -> [String] {
        var cleaned = text
        // [label](target) → label
        cleaned = cleaned.replacingOccurrences(of: #"\]\([^)\s]*\)"#, with: "]", options: .regularExpression)
        cleaned = cleaned.replacingOccurrences(of: "```", with: "\n")
        cleaned = cleaned.replacingOccurrences(of: #"\[citation:\d+\]"#, with: "", options: .regularExpression)
        var result: [String] = []
        var current = ""
        var previous: Character?
        for ch in cleaned {
            if ch == "\n" {
                flush(&current, into: &result)
            } else if previous == ".", ch.isWhitespace {
                flush(&current, into: &result)
            } else {
                current.append(ch)
                if "。！？!?…".contains(ch) { flush(&current, into: &result) }
            }
            previous = ch
        }
        flush(&current, into: &result)
        return result
    }

    private static func flush(_ current: inout String, into result: inout [String]) {
        if !key(current).isEmpty { result.append(current) }
        current = ""
    }

    /// Rough speaking time: Chinese about 4.2 characters a second, Latin letters about 13.5, digits slower,
    /// plus a short breath.
    static func estimatedSeconds(_ sentence: String) -> Double {
        var seconds = 0.25
        for scalar in sentence.unicodeScalars {
            switch scalar.value {
            case 0x3400...0x9FFF, 0xF900...0xFAFF, 0x3040...0x30FF, 0xAC00...0xD7AF:
                seconds += 1 / 4.2
            case 0x30...0x39:
                seconds += 1 / 5
            default:
                if CharacterSet.letters.contains(scalar) { seconds += 1 / 13.5 }
            }
        }
        return seconds
    }
}

/// Which sentence is being read at a playback time.
struct ReadAlongTimeline: Sendable {
    let sentences: [String]
    let keys: [String]
    private let estimates: [Double]

    init(text: String) {
        sentences = ReadAlong.sentences(text)
        keys = sentences.map { ReadAlong.key($0) }
        estimates = sentences.map { ReadAlong.estimatedSeconds($0) }
    }

    /// The sentence playing at `time` (seconds of audio played). `pauses` are the silences found so far.
    /// Each sentence ends at a pause in a plausible window around its estimated end: commas pause too, so
    /// the pick favours long pauses near the estimate over the first short one. The estimate scales with how
    /// fast the voice has actually been.
    func sentence(at time: Double, pauses: [ReadAlongPause]) -> Int? {
        guard !sentences.isEmpty, time >= 0 else { return nil }
        var start = 0.0
        var weight = 0.0
        var scale = 1.0
        var cursor = 0
        for index in sentences.indices {
            let estimate = estimates[index] * scale
            let expected = start + estimate
            var end = expected
            while cursor < pauses.count, pauses[cursor].at < start + estimate * 0.5 { cursor += 1 }
            var best: Int?
            var bestScore = 0.0
            var probe = cursor
            while probe < pauses.count, pauses[probe].at <= start + estimate * 1.6 {
                let distance = min(1, abs(pauses[probe].at - expected) / max(estimate, 0.3))
                let score = pauses[probe].length * (1 - 0.6 * distance)
                if score > bestScore {
                    bestScore = score
                    best = probe
                }
                probe += 1
            }
            if let best {
                end = pauses[best].at
                cursor = best + 1
            }
            weight += estimates[index]
            if weight > 0 { scale = min(2, max(0.5, end / weight)) }
            if time < end { return index }
            start = end
        }
        return sentences.count - 1
    }

    func sentence(at time: Double, pauses: [Double]) -> Int? {
        sentence(at: time, pauses: pauses.map { ReadAlongPause(at: $0, length: 0.3) })
    }
}

/// A silence in the voice: its middle and how long it lasted, in seconds.
struct ReadAlongPause: Equatable, Sendable {
    var at: Double
    var length: Double
}

/// Finds pauses in mono audio as it arrives: 20 ms windows quieter than `threshold` for at least `minimum`.
struct PauseDetector: Sendable {
    let sampleRate: Double
    var threshold: Float = 0.012
    var minimum: Double = 0.18

    private(set) var found: [ReadAlongPause] = []
    var pauses: [Double] { found.map(\.at) }
    private var position = 0
    private var window: [Float] = []
    private var quietSince: Int?

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
    }

    mutating func append(_ samples: [Float]) {
        let size = max(1, Int(sampleRate * 0.02))
        for sample in samples {
            window.append(sample)
            if window.count == size { close(window, size: size) }
        }
    }

    private mutating func close(_ samples: [Float], size: Int) {
        var sum: Float = 0
        for value in samples { sum += value * value }
        let rms = (sum / Float(size)).squareRoot()
        let start = position
        position += size
        window.removeAll(keepingCapacity: true)
        if rms < threshold {
            if quietSince == nil { quietSince = start }
        } else if let since = quietSince {
            quietSince = nil
            let length = Double(start - since) / sampleRate
            // Silence before the first word is the lead-in, not a sentence end.
            if length >= minimum, since > 0 {
                found.append(ReadAlongPause(at: Double(since + start) / 2 / sampleRate, length: length))
            }
        }
    }
}
