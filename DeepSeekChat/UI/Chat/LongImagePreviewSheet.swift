import SwiftUI

/// What the preview sheet renders: a conversation and the messages picked from it.
struct LongImageRequest: Identifiable {
    let id = UUID()
    var session: Session
    var messages: [Message]
}

/// Shows the long image before it leaves the app: the picture, the one choice that changes it (naming the
/// model), and Share as the single filled button.
struct LongImagePreviewSheet: View {
    var request: LongImageRequest
    @Bindable var settings: AppSettings
    /// Called once the share sheet has been opened, so the caller can leave selection mode.
    var onShare: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var failed = false
    @State private var file: SharedFile?
    @State private var temporaryDirectory: URL?

    private struct SharedFile: Identifiable {
        let id = UUID()
        let url: URL
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let image {
                    let shape = RoundedRectangle(cornerRadius: DSRadius.bubble, style: .continuous)
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(shape)
                        .shadow(color: .black.opacity(0.08), radius: 16, y: 6)
                        .padding(.horizontal, DSSpacing.xl)
                        .padding(.vertical, DSSpacing.md)
                        .frame(maxWidth: 520)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel(tr("longImagePreviewTitle"))
                } else if failed {
                    Text(tr("exportFailed"))
                        .foregroundStyle(Color.secondaryText)
                        .padding(DSSpacing.xxl)
                } else {
                    ProgressView()
                        .padding(DSSpacing.xxl)
                }
            }
            .clipShape(TopEdgeClip())
            .hideTopScrollEdgeEffect()
            .background(Color.settingsBackground)
            .safeAreaInset(edge: .bottom, spacing: 0) { controls }
            .navigationTitle(tr("longImagePreviewTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { closeButton }
            }
            .sheet(item: $file, onDismiss: removeTemporaryFiles) { file in
                ActivityView(activityItems: [file.url])
                    .ignoresSafeArea()
            }
        }
        .task(id: settings.longImageShowsModelInfo) {
            do {
                image = try await ConversationImageExporter.render(
                    session: request.session,
                    messages: request.messages,
                    locale: settings.locale,
                    showModelInfo: settings.longImageShowsModelInfo
                )
                failed = false
            } catch is CancellationError {
                // The switch was flipped again; the newer render takes over.
            } catch {
                image = nil
                failed = true
            }
        }
    }

    @ViewBuilder
    private var closeButton: some View {
        if #available(iOS 26, *) {
            Button(role: .close) { dismiss() }
        } else {
            Button(tr("cancel")) { dismiss() }
        }
    }

    private var controls: some View {
        VStack(spacing: DSSpacing.md) {
            Toggle(tr("longImageShowModel"), isOn: $settings.longImageShowsModelInfo)
                .tint(Color.brand)
                .padding(.horizontal, DSSpacing.lg)
                .frame(minHeight: 52)
                .background(
                    Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: DSRadius.composer, style: .continuous)
                )
                .accessibilityIdentifier("longImage.showModel")

            Button {
                share()
            } label: {
                Label(tr("share"), systemImage: "square.and.arrow.up")
                    .font(DSFont.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Color.brand)
            .disabled(image == nil)
            .accessibilityIdentifier("longImage.share")
        }
        .padding(.horizontal, DSSpacing.lg)
        .padding(.vertical, DSSpacing.md)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background(Color.settingsBackground)
    }

    private func share() {
        guard let image else { return }
        do {
            let url = try ConversationImageExporter.writePNG(image, title: request.session.title, locale: settings.locale)
            temporaryDirectory = url.deletingLastPathComponent()
            file = SharedFile(url: url)
            onShare()
        } catch {
            failed = true
        }
    }

    private func removeTemporaryFiles() {
        guard let temporaryDirectory else { return }
        try? FileManager.default.removeItem(at: temporaryDirectory)
        self.temporaryDirectory = nil
    }
}
