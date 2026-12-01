import SwiftUI
import UIKit

/// Bounded memory cache for explicitly user-loaded remote images so scrolling offscreen and back preserves them.
@MainActor
final class RemoteImageMemoryCache {
    static let shared = RemoteImageMemoryCache()
    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 48
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()

    func image(for urlString: String) -> UIImage? {
        cache.object(forKey: urlString as NSString)
    }

    func store(_ image: UIImage, for urlString: String) {
        let bytes: Int
        if let cg = image.cgImage {
            bytes = cg.bytesPerRow * cg.height
        } else {
            bytes = Int(image.size.width * image.size.height * 4)
        }
        cache.setObject(image, forKey: urlString as NSString, cost: max(1, bytes))
    }
}

struct MarkdownImageView: View {
    var urlString: String
    var alt: String

    @Environment(\.displayScale) private var displayScale
    @Environment(\.markdownImageExport) private var imageExport
    @State private var activeURLString: String
    @State private var loadState: RemoteImageLoadState = .idle
    @State private var decodedImage: UIImage?
    @State private var loadTask: Task<Void, Never>?

    init(urlString: String, alt: String) {
        self.urlString = urlString
        self.alt = alt
        _activeURLString = State(initialValue: urlString)
    }

    private var trimmedAlt: String {
        alt.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var displayTitle: String {
        trimmedAlt.isEmpty ? tr("remoteImageDefaultAlt") : trimmedAlt
    }

    private var displayHost: String {
        if case let .redirected(_, targetHost) = loadState {
            return targetHost
        }
        return RemoteImagePolicy.displayHost(for: activeURLString)
    }

    private var httpsURL: URL? {
        RemoteImagePolicy.validatedHTTPSURL(activeURLString)
    }

    private var resolvedLoadedImage: UIImage? {
        decodedImage ?? RemoteImageMemoryCache.shared.image(for: urlString)
    }

    var body: some View {
        Group {
            if let image = resolvedLoadedImage {
                loadedImageView(image)
            } else if imageExport != nil {
                // Nothing is fetched for a still picture: it names the image and where it lives.
                cardContent(
                    iconName: "photo",
                    isLoading: false,
                    subtitle: displayHost,
                    isError: false,
                    cardShape: RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)
                )
            } else if httpsURL == nil {
                blockedCard
            } else {
                tapToLoadButton
            }
        }
        .onChange(of: urlString) { _, newValue in
            resetState(for: newValue)
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            if loadState == .loading {
                loadState = .idle
            }
        }
    }

    private func loadedImageView(_ image: UIImage) -> some View {
        VStack(alignment: .leading, spacing: DSSpacing.xs) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: 480)
                .clipShape(RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous))
            if !trimmedAlt.isEmpty {
                Text(trimmedAlt)
                    .font(DSFont.caption)
                    .foregroundStyle(Color.secondaryText)
            }
        }
    }

    private var tapToLoadButton: some View {
        let isLoading = (loadState == .loading)
        let isError = (loadState == .failed || loadState == .tooLarge)
        let actionText: String = switch loadState {
        case .loading:
            tr("remoteImageLoading")
        case .tooLarge:
            tr("remoteImageTooLarge")
        case .failed:
            tr("remoteImageLoadFailed")
        case let .redirected(_, targetHost):
            tr("remoteImageRedirectPrompt", ["host": targetHost])
        default:
            tr("remoteImageTapToLoad")
        }
        let iconName: String = switch loadState {
        case .failed, .tooLarge:
            "exclamationmark.triangle"
        case .redirected:
            "arrow.triangle.turn.up.right.diamond"
        default:
            "photo"
        }
        let subtitle: String = if case .redirected = loadState {
            actionText
        } else {
            displayHost.isEmpty ? actionText : "\(displayHost) · \(actionText)"
        }
        let cardShape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)

        return Button {
            startLoad()
        } label: {
            cardContent(
                iconName: iconName,
                isLoading: isLoading,
                subtitle: subtitle,
                isError: isError,
                cardShape: cardShape
            )
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityIdentifier("markdown.remoteImage.placeholder")
    }

    private var blockedCard: some View {
        let subtitle = displayHost.isEmpty
            ? tr("remoteImageHTTPSOnly")
            : "\(displayHost) · \(tr("remoteImageHTTPSOnly"))"
        let cardShape = RoundedRectangle(cornerRadius: DSRadius.small, style: .continuous)

        return cardContent(
            iconName: "lock.slash",
            isLoading: false,
            subtitle: subtitle,
            isError: false,
            cardShape: cardShape
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(displayTitle), \(subtitle)")
        .accessibilityIdentifier("markdown.remoteImage.blocked")
    }

    private func cardContent(
        iconName: String,
        isLoading: Bool,
        subtitle: String,
        isError: Bool,
        cardShape: RoundedRectangle
    ) -> some View {
        HStack(spacing: DSSpacing.sm) {
            Group {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: iconName)
                        .foregroundStyle(isError ? Color.errorText : Color.secondaryText)
                }
            }
            .frame(width: 22, height: 22)

            VStack(alignment: .leading, spacing: 2) {
                Text(displayTitle)
                    .font(DSFont.meta.weight(.medium))
                    .foregroundStyle(Color.primaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(subtitle)
                    .font(DSFont.caption)
                    .foregroundStyle(isError ? Color.errorText : Color.secondaryText)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, DSSpacing.md)
        .padding(.vertical, DSSpacing.sm + 2)
        .frame(maxWidth: 420, alignment: .leading)
        .background(isError ? Color.errorFill : Color.subtleFill, in: cardShape)
        .overlay(
            cardShape.stroke(
                isError ? Color.errorText.opacity(0.3) : Color.hairline,
                lineWidth: 0.75
            )
        )
        .contentShape(cardShape)
    }

    private func startLoad() {
        let targetURLString: String
        if case let .redirected(redirectURL, _) = loadState {
            targetURLString = redirectURL.absoluteString
            activeURLString = targetURLString
        } else {
            targetURLString = activeURLString
        }
        guard RemoteImagePolicy.validatedHTTPSURL(targetURLString) != nil,
              loadState != .loading else { return }

        loadTask?.cancel()
        loadState = .loading
        let scale = max(1, displayScale)
        let maxPixelSize = max(480, Int(ceil(640 * scale)))
        let originalURL = urlString

        loadTask = Task {
            let result = await RemoteImageLoader.shared.load(urlString: targetURLString)
            guard !Task.isCancelled else { return }
            switch result {
            case let .loaded(data):
                let cgImage = await Task.detached(priority: .userInitiated) {
                    RemoteImageDecoder.downsampleCGImage(data: data, maxPixelSize: maxPixelSize)
                }.value
                guard !Task.isCancelled else { return }
                if let cgImage {
                    let image = UIImage(cgImage: cgImage, scale: scale, orientation: .up)
                    RemoteImageMemoryCache.shared.store(image, for: originalURL)
                    RemoteImageMemoryCache.shared.store(image, for: targetURLString)
                    decodedImage = image
                    loadState = .loaded(data)
                } else {
                    decodedImage = nil
                    loadState = .failed
                }
            case let .redirected(redirectURL, redirectHost):
                decodedImage = nil
                loadState = .redirected(targetURL: redirectURL, targetHost: redirectHost)
            case .tooLarge:
                decodedImage = nil
                loadState = .tooLarge
            case .blockedNonHTTPS:
                decodedImage = nil
                loadState = .blockedNonHTTPS
            case .failed:
                decodedImage = nil
                loadState = .failed
            case .idle:
                decodedImage = nil
                loadState = .idle
            case .loading:
                break
            }
            loadTask = nil
        }
    }

    private func resetState(for newURL: String) {
        loadTask?.cancel()
        loadTask = nil
        activeURLString = newURL
        decodedImage = RemoteImageMemoryCache.shared.image(for: newURL)
        loadState = .idle
    }
}
