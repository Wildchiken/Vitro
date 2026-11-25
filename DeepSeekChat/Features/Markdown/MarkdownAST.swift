import Foundation

// Markdown syntax tree (Foundation only, so the parser can be unit-tested with plain `swiftc`).
//
// Block parsing keeps leaf text raw (`paragraph`, `heading`, table cells); inline parsing happens
// lazily at render time through `MarkdownInlineCache`, so while a reply streams only the blocks whose
// source changed are re-parsed.

enum MarkdownTableAlignment: Hashable, Sendable {
    case none, left, center, right
}

struct MarkdownTable: Hashable, Sendable {
    var alignments: [MarkdownTableAlignment]
    /// Raw inline source of the header cells.
    var header: [String]
    /// Raw inline source of the body cells; rows are padded / truncated to the header width.
    var rows: [[String]]
}

struct MarkdownListItem: Hashable, Sendable {
    /// GFM task list state; `nil` for a normal item.
    var checked: Bool?
    var blocks: [MarkdownBlock]
}

indirect enum MarkdownBlock: Hashable, Sendable {
    /// Raw inline source (lines joined with `\n`).
    case paragraph(String)
    case heading(level: Int, text: String)
    /// Fenced code. `closed == false` while the closing fence has not arrived yet (streaming).
    case code(language: String, code: String, closed: Bool)
    /// Display math (`$$ … $$` or `\[ … \]`).
    case math(String, closed: Bool)
    case quote([MarkdownBlock])
    case list(ordered: Bool, start: Int, items: [MarkdownListItem])
    case table(MarkdownTable)
    case thematicBreak

    var kind: Kind {
        switch self {
        case .paragraph: .paragraph
        case let .heading(level, _): level <= 3 ? .majorHeading : .minorHeading
        case .code: .code
        case .math: .math
        case .quote: .quote
        case .list: .list
        case .table: .table
        case .thematicBreak: .rule
        }
    }

    enum Kind: Hashable, Sendable {
        case paragraph, majorHeading, minorHeading, code, math, quote, list, table, rule
    }
}

indirect enum MarkdownInline: Hashable, Sendable {
    case text(String)
    /// Soft line break — DeepSeek renders every source newline as a visual line break.
    case softBreak
    case hardBreak
    case code(String)
    case emphasis([MarkdownInline])
    case strong([MarkdownInline])
    case strikethrough([MarkdownInline])
    /// `url` is the raw destination; the renderer sanitizes it.
    case link(url: String, title: String?, children: [MarkdownInline])
    case image(url: String, alt: String)
    case math(String)
    /// `[citation:N]` marker, `N` = `Source.index`.
    case citation(Int)
}

extension MarkdownInline {
    /// Plain text of the node (used for image alt text and accessibility).
    var plainText: String {
        switch self {
        case let .text(text): text
        case .softBreak, .hardBreak: "\n"
        case let .code(code): code
        case let .emphasis(children), let .strong(children), let .strikethrough(children):
            children.map(\.plainText).joined()
        case let .link(_, _, children): children.map(\.plainText).joined()
        case let .image(_, alt): alt
        case let .math(tex): tex
        case .citation: ""
        }
    }

    var containsImage: Bool {
        switch self {
        case .image: true
        case let .emphasis(children), let .strong(children), let .strikethrough(children),
             let .link(_, _, children):
            children.contains { $0.containsImage }
        default: false
        }
    }
}
