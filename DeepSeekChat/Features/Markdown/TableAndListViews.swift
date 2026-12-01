import SwiftUI

// MARK: - Block Math

struct MathBlockView: View {
    var tex: String
    var fontSize: CGFloat
    var style: MarkdownStyle

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.markdownImageExport) private var imageExport
    @State private var rendered: (key: MathRenderKey, snapshot: MathSnapshot)?

    private var key: MathRenderKey {
        MathRenderKey(latex: tex, displayMode: true, fontSize: fontSize, isDark: colorScheme == .dark, isMuted: style == .thinking)
    }

    var body: some View {
        if let imageExport {
            still(imageExport)
        } else {
            live
        }
    }

    /// A formula wider than the picture shrinks to fit instead of scrolling.
    @ViewBuilder
    private func still(_ export: MarkdownImageExport) -> some View {
        if let snap = MathSnapshotStore.shared.cachedSnapshot(for: key) {
            Image(uiImage: snap.image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: snap.size.width, maxHeight: snap.size.height)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
        } else {
            let _ = export.needs(key)
            source
        }
    }

    /// The LaTeX itself, for a formula KaTeX cannot draw.
    private var source: some View {
        Text(tex)
            .font(.system(size: max(12, fontSize * 0.9), design: .monospaced))
            .foregroundStyle(Color.secondaryText)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 8)
    }

    @ViewBuilder
    private var live: some View {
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
                }
                .transition(.opacity)
            } else if MathSnapshotStore.shared.hasFailed(activeKey) {
                source
                    .textSelection(.enabled)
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
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.markdownImageExport) private var imageExport
    @Environment(\.findHighlight) private var findHighlight
    @State private var canScrollRight = false

    private static let cellPadding: CGFloat = 10
    /// How far text and padding shrink to keep a wide table inside a still picture.
    private static let smallestStillScale: CGFloat = 0.75

    private struct Columns {
        var minimum: [Double]
        var ideal: [Double]
    }

    var body: some View {
        Group {
            if let imageExport {
                still(width: imageExport.contentWidth)
            } else {
                live
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                .stroke(Color.hairline, lineWidth: 0.5)
        )
    }

    private var live: some View {
        let columns = measureColumns()
        return ViewThatFits(in: .horizontal) {
            // Every column on screen, text wrapping inside it.
            grid(columns, fits: true)
            // Too many columns for that: one-line widths, scrolled sideways.
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    grid(columns, fits: false)
                }
                .task(id: findHighlight) {
                    // A found term may sit in a column that starts off screen.
                    guard let column = foundColumn, column > 0 else { return }
                    try? await Task.sleep(for: .milliseconds(100))
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo("column-\(column)", anchor: .center)
                }
            }
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.width > geometry.containerSize.width + 2
                    && geometry.visibleRect.maxX < geometry.contentSize.width - 2
            } action: { _, scrollable in
                canScrollRight = scrollable
            }
            // Fade the clipped edge so a cut-off column reads as "scroll for more", not as a rendering bug.
            .overlay(alignment: .trailing) {
                if canScrollRight {
                    LinearGradient(
                        colors: [.clear, Color.chatBackground.opacity(0.85), Color.chatBackground],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: 44)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    /// Column of the first cell, read row by row, that contains the found term.
    private var foundColumn: Int? {
        guard let findHighlight else { return nil }
        for cells in [table.header] + table.rows {
            if let column = cells.firstIndex(where: { !ConversationFind.ranges(of: findHighlight, in: $0).isEmpty }) {
                return column
            }
        }
        return nil
    }

    /// Every column stays in the picture: a table too wide for it gets smaller text first.
    private func still(width: CGFloat) -> some View {
        var scale: CGFloat = 1
        var columns = measureColumns()
        let needed = columns.minimum.reduce(0, +)
        if needed > Double(width) {
            scale = max(Self.smallestStillScale, CGFloat(Double(width) / needed))
            columns = measureColumns(scale: scale)
        }
        return grid(columns, fits: true, scale: scale, shrinksToFit: true)
    }

    private func grid(_ columns: Columns, fits: Bool, scale: CGFloat = 1, shrinksToFit: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            row(table.header, columns: columns, isHeader: true, fits: fits, scale: scale, shrinksToFit: shrinksToFit)
                .background(Color.subtleFill)

            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, cells in
                row(cells, columns: columns, isHeader: false, fits: fits, scale: scale, shrinksToFit: shrinksToFit)
                    .background(Color.chatBackground)
                    .overlay(alignment: .top) {
                        Rectangle().fill(Color.hairline).frame(height: 0.5)
                    }
            }
        }
    }

    private func row(
        _ cells: [String], columns: Columns, isHeader: Bool, fits: Bool, scale: CGFloat, shrinksToFit: Bool
    ) -> some View {
        TableRowLayout(minimum: columns.minimum, ideal: columns.ideal, fits: fits, shrinksToFit: shrinksToFit) {
            ForEach(0..<table.header.count, id: \.self) { col in
                cellView(col < cells.count ? cells[col] : "", column: col, isHeader: isHeader, scale: scale)
                    .id(isHeader ? "column-\(col)" : "cell-\(col)")
            }
        }
    }

    private func cellView(_ raw: String, column: Int, isHeader: Bool, scale: CGFloat) -> some View {
        let numeric = column < table.alignments.count && table.alignments[column] == .right && isNumericColumn(column)
        return InlineTextView(
            nodes: MarkdownParseCache.inlines(for: raw),
            fontSize: (isHeader ? headerFontSize : cellFontSize) * scale,
            weight: isHeader ? .medium : .regular,
            style: isHeader ? .thinking : style,
            sources: sources,
            allowNativeSelection: false,
            padsInlineCode: false
        )
        .monospacedDigit()
        .multilineTextAlignment(numeric ? .trailing : .leading)
        .padding(.horizontal, Self.cellPadding * scale)
        .padding(.vertical, 10 * scale)
        .frame(maxWidth: .infinity, alignment: numeric ? .trailing : .leading)
    }

    /// Narrowest and one-line width of each column, padding included.
    private func measureColumns(scale: CGFloat = 1) -> Columns {
        let cellFontSize = cellFontSize * scale
        let headerFontSize = headerFontSize * scale
        // About five characters a line; below that, sideways scrolling reads better than wrapping.
        let readable = cellFontSize * 4.5
        // A long address or identifier may break mid-word rather than force the whole table to scroll.
        let longestWord = cellFontSize * 10
        // One very long cell must not take all the spare room, or stretch a scrolled column past reading width.
        let widest = max(300, cellFontSize * 18)
        let padding = Self.cellPadding * 2 * scale

        var columns = Columns(minimum: [], ideal: [])
        for column in table.header.indices {
            var word: CGFloat = 0
            var line: CGFloat = 0
            let header = measure(table.header[column], fontSize: headerFontSize, weight: .medium, style: .thinking)
            word = header.word
            line = header.line
            for cells in table.rows where column < cells.count {
                let size = measure(cells[column], fontSize: cellFontSize, weight: .regular, style: style)
                word = max(word, size.word)
                line = max(line, size.line)
            }
            let ideal = min(line, widest) + padding
            let minimum = max(readable, min(word, longestWord)) + padding
            columns.minimum.append(Double(min(minimum, ideal)))
            columns.ideal.append(Double(ideal))
        }
        return columns
    }

    /// Width of the cell's longest unbreakable run and of the whole cell on one line.
    private func measure(_ raw: String, fontSize: CGFloat, weight: Font.Weight, style: MarkdownStyle) -> (word: CGFloat, line: CGFloat) {
        let text = MarkdownAttributedBuilder.build(
            nodes: MarkdownParseCache.inlines(for: raw),
            fontSize: fontSize,
            weight: weight,
            style: style,
            sources: sources,
            isDark: colorScheme == .dark,
            renderedMath: [:]
        )
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        let line = text.boundingRect(with: unbounded, options: .usesLineFragmentOrigin, context: nil).width
        let word = TableColumnSizing.unbreakableRuns(in: text.string)
            .map { text.attributedSubstring(from: NSRange($0, in: text.string)).size().width }
            .max() ?? 0
        // A little slack: SwiftUI's own layout (with monospaced digits) can come out a hair wider.
        return (ceil(word) + 2, ceil(line) + 2)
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

/// One table row. Every row of a table is given the same column sizes, so the columns line up without a `Grid`,
/// which cannot divide the screen's width between them.
private struct TableRowLayout: Layout {
    var minimum: [Double]
    var ideal: [Double]
    /// `true` shares the proposed width between the columns; `false` keeps their one-line widths.
    var fits: Bool
    /// Keeps every column inside the proposed width, even below the minimums.
    var shrinksToFit = false

    private func widths(proposed: CGFloat?) -> [CGFloat] {
        guard fits else { return ideal.map { CGFloat($0) } }
        // No width proposed is `ViewThatFits` asking how narrow the table can be.
        guard let proposed else { return minimum.map { CGFloat($0) } }
        return TableColumnSizing.widths(
            minimum: minimum, ideal: ideal, available: Double(proposed), shrinksToFit: shrinksToFit
        ).map { CGFloat($0) }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let widths = widths(proposed: proposal.width)
        let height = zip(subviews, widths)
            .map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            .max() ?? 0
        return CGSize(width: widths.reduce(0, +), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(proposed: bounds.width)) {
            subview.place(
                at: CGPoint(x: x, y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: width, height: bounds.height)
            )
            x += width
        }
    }
}
