import SwiftUI

/// Bottom sheet displaying cited or searched web sources (port of `SearchPanel.tsx` + `SourceCard.tsx`).
struct SourcesSheet: View {
    var payload: SourcesPayload
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: DSSpacing.md) {
                    ForEach(payload.sources) { source in
                        SourceCardRow(source: source, highlighted: payload.focused?.url == source.url)
                    }
                }
                .padding(.horizontal, DSSpacing.lg)
                .padding(.vertical, DSSpacing.md)
            }
            .background(Color.settingsBackground)
            .softScrollEdges(.all)
            .navigationTitle(payload.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("done")) { dismiss() }
                }
            }
        }
        .overlay { ToastOverlay(isSheetContext: true) }
    }
}

private struct SourceCardRow: View {
    var source: Source
    var highlighted: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.windowSession) private var windowSession

    private var webURL: URL? {
        guard let url = URL(string: source.url),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host?.isEmpty == false else { return nil }
        return url
    }

    private var publishedText: String? {
        guard let raw = source.publishedAt?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let date = HistoryArchive.Time.parseLenient(raw) {
            return Self.dateFormatter.string(from: date)
        }
        return raw
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy/MM/dd"
        return f
    }()

    var body: some View {
        Button {
            if let webURL { openURL(webURL) }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("\(source.index)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(Color.brand)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.toggleOnFill, in: Capsule())

                    SiteIconView(source: source, size: 16)

                    if !source.siteName.isEmpty {
                        Text(source.siteName)
                            .font(.caption)
                            .foregroundStyle(Color.secondaryText)
                            .lineLimit(1)
                    }

                    if !source.siteName.isEmpty, publishedText != nil {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }

                    if let publishedText {
                        Text(publishedText)
                            .font(.caption)
                            .foregroundStyle(Color.secondaryText)
                            .lineLimit(1)
                    }

                    Spacer()

                    if webURL != nil {
                        Image(systemName: "arrow.up.right")
                            .font(DSFont.caption.weight(.semibold))
                            .imageScale(.small)
                            .foregroundStyle(.tertiary)
                    }
                }

                Text(source.title)
                    .font(DSFont.rowTitle.weight(.semibold))
                    .foregroundStyle(Color.primaryText)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)

                if let snippet = source.snippet, !snippet.isEmpty {
                    Text(snippet)
                        .font(DSFont.meta)
                        .foregroundStyle(Color.secondaryText)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                }
            }
            .padding(DSSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.elevatedFill, in: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                    .stroke(highlighted ? Color.brand.opacity(0.65) : Color.hairline.opacity(0.75), lineWidth: highlighted ? 1.5 : 0.5)
            )
            .contentShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .contextMenu {
            if let webURL {
                Button {
                    openURL(webURL)
                } label: {
                    Label(tr("openInBrowser"), systemImage: "safari")
                }
            }
            Button {
                UIPasteboard.general.string = source.url
                windowSession.toast.show(tr("copied"), style: .success)
            } label: {
                Label(tr("copyLink"), systemImage: "doc.on.doc")
            }
        }
    }
}
