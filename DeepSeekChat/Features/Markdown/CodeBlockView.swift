import SwiftUI
import UIKit

/// Fenced code block & inline/fullscreen Mermaid switcher with cached syntax highlighting.
struct CodeBlockView: View {
    var language: String
    var code: String
    var isStreaming: Bool

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .footnote) private var codeFontSize: CGFloat = 13.5
    @State private var showDiagram = true
    @State private var wrapLines = false
    @State private var canScrollRight = false
    @State private var showFullScreenDiagram = false
    @State private var copied = false
    @State private var copyTrigger = 0
    @State private var copyTask: Task<Void, Never>?

    private var isMermaid: Bool {
        language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "mermaid"
    }

    private var label: String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "text" : trimmed
    }

    var body: some View {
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
                .excludesDrawerGesture(true)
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
        .background(Color.codeBlockBackground)
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                .stroke(Color.hairline, lineWidth: 0.5)
        )
        .sheet(isPresented: $showFullScreenDiagram) {
            MermaidFullScreenSheet(code: code)
        }
    }

    private var codeText: some View {
        Text(MarkdownHighlighter.highlight(Self.normalizeIndentation(code), language: language, isDark: colorScheme == .dark))
            .font(.system(size: codeFontSize, design: .monospaced))
            .lineSpacing(3.5)
            .textSelection(.enabled)
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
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
