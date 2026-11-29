import SwiftUI

/// Pill above the composer that brings back new-chat drafts the user left behind (one, or a menu of several).
struct PreservedDraftBar: View {
    var keys: [String]
    var onRestore: () -> Void

    @Environment(\.appContainer) private var container
    @Environment(\.windowSession) private var windowSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var drafts: DraftStore { container.drafts }

    var body: some View {
        if keys.count == 1, let singleKey = keys.first {
            Button {
                withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                    _ = windowSession.switchToPreservedNewChatDraft(using: drafts)
                }
                onRestore()
            } label: {
                preservedDraftPillLabel(
                    title: tr("restorePreviousDraft"),
                    snippet: draftSnippet(for: singleKey)
                )
            }
            .buttonStyle(TactileScaleButtonStyle(scale: 0.97))
            .accessibilityIdentifier("composer.restoreDraftButton")
        } else if keys.count > 1 {
            Menu {
                ForEach(Array(keys.enumerated().reversed()), id: \.element) { index, key in
                    Button {
                        withAnimation(reduceMotion ? nil : DSMotion.quickSpring) {
                            _ = windowSession.switchToPreservedNewChatDraft(at: index, using: drafts)
                        }
                        onRestore()
                    } label: {
                        Text(draftSnippet(for: key))
                    }
                }
            } label: {
                preservedDraftPillLabel(
                    title: tr("savedDraftsCount", ["count": String(keys.count)]),
                    snippet: draftSnippet(for: keys.last ?? "")
                )
            }
            .tint(nil)
            .accessibilityIdentifier("composer.restoreDraftButton")
        }
    }

    private func preservedDraftPillLabel(title: String, snippet: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.uturn.backward")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.brandText)
            Text(title)
                .font(DSFont.caption.weight(.semibold))
                .foregroundStyle(Color.brandText)
                .lineLimit(1)
            if !snippet.isEmpty {
                Text("· \(snippet)")
                    .font(DSFont.caption)
                    .foregroundStyle(Color.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 30)
        .background(Color.elevatedFill, in: Capsule())
        .overlay(Capsule().stroke(Color.hairline, lineWidth: 0.75))
    }

    private func draftSnippet(for key: String) -> String {
        let saved = drafts.draft(for: key)
        let trimmed = saved.text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        if !trimmed.isEmpty {
            return String(trimmed.prefix(32))
        }
        if !saved.attachments.isEmpty {
            return tr("savedDraftAttachmentsOnly", ["count": String(saved.attachments.count)])
        }
        return ""
    }
}
