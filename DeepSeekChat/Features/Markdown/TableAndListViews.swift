import SwiftUI

// MARK: - Block Math

struct MathBlockView: View {
    var tex: String
    var fontSize: CGFloat
    var style: MarkdownStyle

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rendered: (key: MathRenderKey, snapshot: MathSnapshot)?

    private var key: MathRenderKey {
        MathRenderKey(latex: tex, displayMode: true, fontSize: fontSize, isDark: colorScheme == .dark, isMuted: style == .thinking)
    }

    var body: some View {
        let activeKey = key
        let resolved = (rendered?.key == activeKey ? rendered?.snapshot : nil)
            ?? MathSnapshotStore.shared.cachedSnapshot(for: activeKey)
        Group {
            if let snap = resolved {
                let rendered = Image(uiImage: snap.image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: snap.size.width, height: snap.size.height)
                    .padding(.vertical, 4)

                ViewThatFits(in: .horizontal) {
                    rendered
                    ScrollView(.horizontal, showsIndicators: false) {
                        rendered
                    }
                    .excludesDrawerGesture(true)
                }
                .transition(.opacity)
            } else if MathSnapshotStore.shared.hasFailed(activeKey) {
                Text(tex)
                    .font(.system(size: max(12, fontSize * 0.9), design: .monospaced))
                    .foregroundStyle(Color.secondaryText)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 8)
            } else {
                let estimatedHeight = max(38, ceil(fontSize * 2.3))
                let estimatedWidth = min(260, max(120, CGFloat(tex.count) * fontSize * 0.35))
                RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                    .fill(Color.subtleFill.opacity(0.65))
                    .frame(width: estimatedWidth, height: estimatedHeight)
                    .padding(.vertical, 4)
                    .accessibilityLabel(tex)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: resolved != nil)
        .task(id: activeKey) {
            if let cached = MathSnapshotStore.shared.cachedSnapshot(for: activeKey) {
                rendered = (activeKey, cached)
                return
            }
            if let snap = await MathSnapshotStore.shared.renderSnapshot(for: activeKey), !Task.isCancelled {
                rendered = (activeKey, snap)
            }
        }
    }
}

// MARK: - Lists

struct ListBlockView: View {
    var ordered: Bool
    var start: Int
    var items: [MarkdownListItem]
    var style: MarkdownStyle
    var isStreaming: Bool
    var sources: [Source]

    @ScaledMetric(relativeTo: .body) private var bodyBaseSize: CGFloat = MarkdownStyle.body.baseFontSize
    @ScaledMetric(relativeTo: .footnote) private var thinkingBaseSize: CGFloat = MarkdownStyle.thinking.baseFontSize
    private var markerFontSize: CGFloat { style == .body ? bodyBaseSize : thinkingBaseSize }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .top, spacing: 8) {
                    marker(index: index, checked: item.checked)
                        .frame(minWidth: max(18, markerFontSize * 1.1), alignment: ordered ? .trailing : .center)
                    BlockListView(
                        blocks: item.blocks,
                        style: style,
                        isStreaming: isStreaming && index == items.count - 1,
                        sources: sources
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func marker(index: Int, checked: Bool?) -> some View {
        if let checked {
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: markerFontSize * 0.9))
                .foregroundStyle(checked ? Color.brand : Color.secondaryText)
                .padding(.top, 3)
        } else if ordered {
            Text("\(start + index).")
                .font(.system(size: markerFontSize))
                .foregroundStyle(Color.secondaryText)
                .monospacedDigit()
        } else {
            Text("•")
                .font(.system(size: markerFontSize, weight: .bold))
                .foregroundStyle(Color.secondaryText)
        }
    }
}

// MARK: - Tables

struct TableBlockView: View {
    var table: MarkdownTable
    var style: MarkdownStyle
    var sources: [Source]

    @ScaledMetric(relativeTo: .footnote) private var headerFontSize: CGFloat = 13
    @ScaledMetric(relativeTo: .subheadline) private var cellFontSize: CGFloat = 14

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tableGrid(expand: true)
            ScrollView(.horizontal, showsIndicators: true) {
                tableGrid(expand: false)
            }
            .excludesDrawerGesture(true)
        }
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                .stroke(Color.hairline, lineWidth: 0.5)
        )
    }

    private func tableGrid(expand: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
            GridRow {
                ForEach(Array(table.header.enumerated()), id: \.offset) { col, raw in
                    cellView(raw, column: col, isHeader: true, expand: expand)
                }
            }
            .background(Color.subtleFill)

            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                Divider().overlay(Color.hairline)
                GridRow {
                    ForEach(0..<table.header.count, id: \.self) { col in
                        let raw = col < row.count ? row[col] : ""
                        cellView(raw, column: col, isHeader: false, expand: expand)
                    }
                }
                .background(Color.chatBackground)
            }
        }
        .frame(maxWidth: expand ? .infinity : nil)
    }

    private func cellView(_ raw: String, column: Int, isHeader: Bool, expand: Bool) -> some View {
        let numeric = column < table.alignments.count && table.alignments[column] == .right && isNumericColumn(column)
        let frameAlign: Alignment = numeric ? .trailing : .leading
        let inlines = MarkdownParseCache.inlines(for: raw)
        return InlineTextView(
            nodes: inlines,
            fontSize: isHeader ? headerFontSize : cellFontSize,
            weight: isHeader ? .medium : .regular,
            style: isHeader ? .thinking : style,
            sources: sources,
            allowNativeSelection: false
        )
        .monospacedDigit()
        .multilineTextAlignment(numeric ? .trailing : .leading)
        .fixedSize(horizontal: isHeader || !expand, vertical: false)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minWidth: max(96, cellFontSize * 5.5), maxWidth: expand ? .infinity : max(260, cellFontSize * 16), alignment: frameAlign)
    }

    private func isNumericColumn(_ column: Int) -> Bool {
        var foundValue = false
        for row in table.rows {
            let raw = column < row.count ? row[column].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            if raw.isEmpty { continue }
            foundValue = true
            if !Self.looksNumeric(raw) { return false }
        }
        return foundValue
    }

    private static func looksNumeric(_ text: String) -> Bool {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["+", "-", "~", "≈", "$", "¥", "€", "£"] {
            while s.hasPrefix(prefix) { s.removeFirst(prefix.count) }
        }
        s = s.trimmingCharacters(in: .whitespaces)
        for suffix in ["%", "ms", "KB", "MB", "GB", "TB", "x", "×", "s"] {
            if s.hasSuffix(suffix) {
                s.removeLast(suffix.count)
                break
            }
        }
        s = s.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty, s.contains(where: \.isNumber) else { return false }
        return s.allSatisfy { $0.isNumber || $0 == "," || $0 == "." || $0 == "_" }
    }
}
