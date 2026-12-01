import SwiftUI
import UIKit

/// Fenced code block & inline/fullscreen Mermaid switcher with cached syntax highlighting.
struct CodeBlockView: View {
    var language: String
    var code: String
    var isStreaming: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.markdownImageExport) private var imageExport
    @Environment(\.findHighlight) private var findHighlight
    @ScaledMetric(relativeTo: .footnote) private var codeFontSize: CGFloat = 13.5
    @State private var showDiagram = true
    @State private var wrapLines = false
    @State private var canScrollRight = false
    @State private var codeScroll = ScrollPosition(edge: .leading)
    @State private var codeWidth: CGFloat = 0
    @State private var showFullScreenDiagram = false
    @State private var copied = false
    @State private var copyTrigger = 0
    @State private var copyTask: Task<Void, Never>?

    private static let codePadding: CGFloat = 13

    private var isMermaid: Bool {
        language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "mermaid"
    }

    private var label: String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "text" : trimmed
    }

    var body: some View {
        Group {
            if imageExport != nil {
                still
            } else {
                live
            }
        }
        .background(Color.codeBlockBackground)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                .stroke(Color.hairline, lineWidth: 0.5)
        )
    }

    /// In a still picture: the language, then every line wrapped. A diagram is drawn by a web view, so it
    /// appears as its source.
    private var still: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label)
                .font(DSFont.caption.weight(.medium))
                .foregroundStyle(Color.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            Divider().overlay(Color.hairline.opacity(0.6))
            highlightedCode(size: stillFontSize, columns: stillColumns)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Small enough that the longest line fits the picture, down to 10.5 pt: a wrapped line loses its
    /// indentation and reads as broken code (Python especially). Only longer lines still wrap.
    private var stillFontSize: CGFloat {
        guard let available = imageExport?.contentWidth else { return codeFontSize }
        let font = UIFont.monospacedSystemFont(ofSize: codeFontSize, weight: .regular)
        let longest = Self.normalizeIndentation(code)
            .split(separator: "\n")
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        let room = available - Self.codePadding * 2 - 2
        guard longest > room else { return codeFontSize }
        return max(10.5, codeFontSize * room / longest)
    }

    private var live: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Color.hairline.opacity(0.6))
            if isMermaid && showDiagram {
                MermaidDiagramView(code: code, isStreaming: isStreaming)
            } else if wrapLines {
                codeText
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    codeText
                        .padding(.trailing, 24)
                }
                .accessibilityIdentifier("codeBlock.horizontalScroll")
                .scrollPosition($codeScroll)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { codeWidth = $0 }
                .task(id: findHighlight) {
                    guard findHighlight != nil else { return }
                    // After a layout pass, so the visible width is known.
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    revealFoundText()
                }
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.width > geometry.containerSize.width + 2
                        && geometry.visibleRect.maxX < geometry.contentSize.width - 2
                } action: { _, scrollable in
                    canScrollRight = scrollable
                }
                .overlay(alignment: .trailing) {
                    if canScrollRight {
                        LinearGradient(
                            colors: [.clear, Color.codeBlockBackground.opacity(0.8), Color.codeBlockBackground],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 56)
                        .allowsHitTesting(false)
                    }
                }
            }
        }
        .sheet(isPresented: $showFullScreenDiagram) {
            MermaidFullScreenSheet(code: code)
        }
    }

    /// Characters that fit one line of the still picture at its font size.
    private var stillColumns: Int? {
        guard let available = imageExport?.contentWidth else { return nil }
        let font = UIFont.monospacedSystemFont(ofSize: stillFontSize, weight: .regular)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        return Int((available - Self.codePadding * 2 - 2) / max(1, advance))
    }

    private var codeText: some View {
        highlightedCode(size: codeFontSize)
            .textSelection(.enabled)
    }

    private func highlightedCode(size: CGFloat, columns: Int? = nil) -> some View {
        var text = MarkdownHighlighter.highlight(Self.normalizeIndentation(code), language: language, isDark: colorScheme == .dark)
        FindHighlight.mark(findHighlight, in: &text)
        if let columns { text = MarkdownHighlighter.hangingWrap(text, columns: columns) }
        return VStack(alignment: .leading, spacing: Self.codeLineSpacing) {
            ForEach(Array(MarkdownHighlighter.pieces(of: text).enumerated()), id: \.offset) { _, piece in
                Text(piece)
            }
        }
        .font(.system(size: size, design: .monospaced))
        .lineSpacing(Self.codeLineSpacing)
        .padding(Self.codePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static let codeLineSpacing: CGFloat = 3.5

    /// A found term far along a long line starts off screen; scroll the line sideways to it.
    private func revealFoundText() {
        let text = Self.normalizeIndentation(code)
        guard let term = findHighlight, codeWidth > 0,
              let match = text.range(of: term, options: ConversationFind.options) else { return }
        let lineStart = text[..<match.lowerBound].lastIndex(of: "\n").map { text.index(after: $0) } ?? text.startIndex
        let font = UIFont.monospacedSystemFont(ofSize: codeFontSize, weight: .regular)
        func width(_ part: Substring) -> CGFloat {
            (String(part) as NSString).size(withAttributes: [.font: font]).width
        }
        let start = Self.codePadding + width(text[lineStart..<match.lowerBound])
        guard start + width(text[match]) > codeWidth - Self.codePadding else { return }
        codeScroll.scrollTo(x: max(0, start - codeWidth / 3))
    }

    private var header: some View {
        HStack(spacing: 4) {
            if isMermaid {
                HStack(spacing: 4) {
                    segmentButton(tr("mermaidDiagram"), active: showDiagram) { showDiagram = true }
                    segmentButton(tr("mermaidCode"), active: !showDiagram) { showDiagram = false }
                }
                .accessibilityLabel(tr("mermaidSwitchLabel"))
            } else {
                Text(label)
                    .font(DSFont.caption.weight(.medium))
                    .foregroundStyle(Color.secondaryText)
            }
            Spacer()
            if isMermaid && showDiagram {
                headerIconButton(
                    icon: "arrow.up.left.and.arrow.down.right",
                    active: false,
                    accessibilityLabel: tr("expandDiagram")
                ) {
                    showFullScreenDiagram = true
                }
            } else {
                headerIconButton(
                    icon: wrapLines ? "arrow.left.and.right" : "arrow.turn.down.left",
                    active: wrapLines,
                    accessibilityLabel: tr(wrapLines ? "unwrapLines" : "wrapLines")
                ) {
                    withAnimation(.snappy(duration: 0.18)) { wrapLines.toggle() }
                }
                .sensoryFeedback(.selection, trigger: wrapLines)
            }
            headerIconButton(
                icon: copied ? "checkmark" : "doc.on.doc",
                active: copied,
                accessibilityLabel: tr("copyCode")
            ) {
                copyTask?.cancel()
                UIPasteboard.general.string = code
                copied = true
                copyTrigger += 1
                copyTask = Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    guard !Task.isCancelled else { return }
                    copied = false
                }
            }
            .sensoryFeedback(.success, trigger: copyTrigger)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.codeBlockBackground)
    }

    private func headerIconButton(
        icon: String,
        active: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(DSFont.meta)
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(active ? Color.brandText : Color.secondaryText)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(-7)
        .accessibilityLabel(accessibilityLabel)
    }

    private static func normalizeIndentation(_ raw: String) -> String {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var idx = line.startIndex
            var prefix = ""
            while idx < line.endIndex && (line[idx] == " " || line[idx] == "\t") {
                prefix += (line[idx] == "\t") ? "    " : " "
                idx = line.index(after: idx)
            }
            return prefix + line[idx...]
        }
        let positiveIndents: [Int] = lines.compactMap { line in
            let spaces = line.prefix(while: { $0 == " " }).count
            let rest = line.dropFirst(spaces)
            guard !rest.isEmpty, !rest.hasPrefix("*"), spaces > 0 else { return nil }
            return spaces
        }
        guard positiveIndents.min() == 2 else {
            return lines.joined(separator: "\n")
        }
        return lines.map { line in
            let spaces = line.prefix(while: { $0 == " " }).count
            let rest = line.dropFirst(spaces)
            guard spaces > 0, !rest.hasPrefix("*") else { return line }
            return String(repeating: " ", count: spaces * 2) + rest
        }.joined(separator: "\n")
    }

    private func segmentButton(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(active ? Color.primary : Color.secondaryText)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(active ? Color.chatBackground : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
