import Foundation

/// Incremental block-level Markdown parser for long streaming replies.
///
/// Once a top-level boundary (blank line followed by an unindented non-list block outside fences
/// and math blocks) is crossed, all preceding blocks are frozen into `frozenBlocks` and never
/// re-parsed as subsequent tokens arrive. Only the active trailing tail slice is re-parsed per tick.
@MainActor
final class IncrementalMarkdownEngine {
    private var lastSource = ""
    private var frozenUTF8Count = 0
    private var frozenBlocks: [MarkdownBlock] = []
    private var tailBlocks: [MarkdownBlock] = []

    var frozenBlockCount: Int { frozenBlocks.count }

    func reset() {
        lastSource = ""
        frozenUTF8Count = 0
        frozenBlocks = []
        tailBlocks = []
    }

    func parse(_ markdown: String, isStreaming: Bool) -> [MarkdownBlock] {
        if !isStreaming || markdown.contains("\r") {
            if !isStreaming && markdown == lastSource && !(frozenBlocks.isEmpty && tailBlocks.isEmpty) {
                return frozenBlocks + tailBlocks
            }
            let parsed = MarkdownBlockParser.parse(markdown)
            lastSource = markdown
            frozenUTF8Count = 0
            frozenBlocks = parsed
            tailBlocks = []
            return parsed
        }

        if markdown == lastSource {
            return frozenBlocks + tailBlocks
        }

        // Only continue incrementally when new tokens strictly append onto `lastSource`
        // and no CR normalization edge is present.
        if markdown.hasPrefix(lastSource),
           !lastSource.isEmpty,
           frozenUTF8Count <= markdown.utf8.count {
            let frozenIndex = markdown.utf8.index(markdown.startIndex, offsetBy: frozenUTF8Count)
            let tail = String(markdown[frozenIndex...])
            if let splitIndex = Self.lastSafeSplitIndex(in: tail) {
                let prefixChunk = String(tail[..<splitIndex])
                let newlyFrozen = MarkdownBlockParser.parse(prefixChunk)
                if !newlyFrozen.isEmpty {
                    frozenBlocks.append(contentsOf: newlyFrozen)
                }
                frozenUTF8Count += tail.utf8.distance(from: tail.startIndex, to: splitIndex)
                let newTail = String(tail[splitIndex...])
                tailBlocks = MarkdownBlockParser.parse(newTail)
            } else {
                tailBlocks = MarkdownBlockParser.parse(tail)
            }
            lastSource = markdown
            return frozenBlocks + tailBlocks
        }

        // Fresh stream seed or edited source: initialize freeze boundary cleanly.
        if let splitIndex = Self.lastSafeSplitIndex(in: markdown) {
            let prefixChunk = String(markdown[..<splitIndex])
            frozenBlocks = MarkdownBlockParser.parse(prefixChunk)
            frozenUTF8Count = markdown.utf8.distance(from: markdown.startIndex, to: splitIndex)
            tailBlocks = MarkdownBlockParser.parse(String(markdown[splitIndex...]))
        } else {
            frozenBlocks = []
            frozenUTF8Count = 0
            tailBlocks = MarkdownBlockParser.parse(markdown)
        }
        lastSource = markdown
        return frozenBlocks + tailBlocks
    }

    /// Finds the latest line-start index preceded by a blank line outside fenced code/math blocks
    /// where the new line has column-0 indent and is not a list item, thematic break, or setext underline.
    /// Everything before that index is finalized under `MarkdownBlockParser`'s block rules.
    private static func lastSafeSplitIndex(in text: String) -> String.Index? {
        var openFence: MarkdownBlockParser.Fence?
        var openMathClose: String?
        var prevWasBlank = false
        var lastSafe: String.Index?

        var lineStart = text.startIndex
        while lineStart < text.endIndex {
            let newline = text[lineStart...].firstIndex(of: "\n")
            let lineEnd = newline ?? text.endIndex
            let line = String(text[lineStart..<lineEnd])
            let trimmed = MarkdownBlockParser.trimLeading(line)
            // Only a finished line may start the unfrozen tail: a line still arriving can become something else
            // ("2" turning into "2. " continues the list above it).
            let canSplit = prevWasBlank && newline != nil && MarkdownBlockParser.indentWidth(line) == 0

            if let fence = openFence {
                if MarkdownBlockParser.isFenceClose(trimmed, fence: fence) {
                    openFence = nil
                }
                prevWasBlank = false
            } else if let close = openMathClose {
                if let range = MarkdownBlockParser.closingRange(of: close, in: line) {
                    openMathClose = nil
                    // The parser reads what follows the closing marker as a new line, which may open a block.
                    let after = String(line[range.upperBound...])
                    if let fence = MarkdownBlockParser.fenceStart(MarkdownBlockParser.trimLeading(after)) {
                        openFence = fence
                    } else if let math = MarkdownBlockParser.mathOpening(after) {
                        openMathClose = math.closed ? nil : math.close
                    }
                }
                prevWasBlank = false
            } else if let fence = MarkdownBlockParser.fenceStart(trimmed) {
                if canSplit { lastSafe = lineStart }
                openFence = fence
                prevWasBlank = false
            } else if let math = MarkdownBlockParser.mathOpening(line) {
                if canSplit { lastSafe = lineStart }
                openMathClose = math.closed ? nil : math.close
                prevWasBlank = false
            } else if MarkdownBlockParser.isBlank(line) {
                prevWasBlank = true
            } else {
                if canSplit, MarkdownBlockParser.listMarker(line) == nil {
                    lastSafe = lineStart
                }
                prevWasBlank = false
            }

            lineStart = lineEnd < text.endIndex ? text.index(after: lineEnd) : text.endIndex
        }

        return lastSafe
    }
}
