import SwiftUI

/// Finds text in the current conversation and jumps to it: the keyboard opens with the sheet, each matching
/// block is one result, and closing the search closes the sheet.
struct FindInConversationSheet: View {
    var session: Session
    var locale: AppLocale
    var onPick: (FindHit, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searching = false
    @State private var entries: [ConversationFind.Entry] = []

    var body: some View {
        NavigationStack {
            List(ConversationFind.hits(for: query, in: entries)) { hit in
                Button {
                    onPick(hit, term)
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tr(hit.isUser ? "findRoleYou" : "findRoleAssistant"))
                            .font(DSFont.caption.weight(.medium))
                            .foregroundStyle(Color.secondaryText)
                        Text(highlighted(hit.snippet))
                            .font(DSFont.rowTitle)
                            .lineLimit(3)
                            .multilineTextAlignment(.leading)
                    }
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("find.result.\(hit.id)")
            }
            .listStyle(.plain)
            .overlay {
                // The app's own words: the system "No Results" view follows the phone's language, not the app's.
                if !term.isEmpty && ConversationFind.hits(for: query, in: entries).isEmpty {
                    ContentUnavailableView(tr("findNoResults"), systemImage: "magnifyingglass")
                }
            }
            .searchable(
                text: $query,
                isPresented: $searching,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: tr("findInChatPrompt")
            )
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .navigationTitle(tr("findInChat"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .task {
            entries = ConversationFind.index(Branches.visibleMessages(session), locale: locale)
            searching = true
        }
        // The search field's own close button is the only one; closing the search closes the sheet.
        .onChange(of: searching) { _, active in
            if !active { dismiss() }
        }
    }

    private var term: String {
        query.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func highlighted(_ snippet: String) -> AttributedString {
        var attributed = AttributedString(snippet)
        attributed.foregroundColor = Color.primaryText
        for range in ConversationFind.ranges(of: term, in: snippet) {
            if let lower = AttributedString.Index(range.lowerBound, within: attributed),
               let upper = AttributedString.Index(range.upperBound, within: attributed) {
                attributed[lower..<upper].foregroundColor = Color.brandText
                attributed[lower..<upper].font = DSFont.rowTitle.weight(.semibold)
            }
        }
        return attributed
    }
}
