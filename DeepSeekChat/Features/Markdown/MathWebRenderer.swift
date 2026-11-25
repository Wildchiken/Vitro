import CryptoKit
import SwiftUI
import UIKit
import WebKit

struct MathRenderKey: Hashable, Sendable {
    var latex: String
    var displayMode: Bool
    var fontSize: CGFloat
    var isDark: Bool
    var isMuted: Bool = false
}

struct MathSnapshot: Sendable {
    var image: UIImage
    var size: CGSize
    /// SwiftUI `Text.baselineOffset` (negative when the formula extends below the baseline).
    var baselineOffset: CGFloat
}

/// Shared offscreen WKWebView that renders LaTeX via bundled KaTeX into crisp Retina UIImage snapshots.
/// Uses per-key async waiter resumption rather than broad Observation tracking so completing one formula
/// only updates the specific message view waiting on that key.
@MainActor
final class MathSnapshotStore: NSObject, WKNavigationDelegate {
    static let shared = MathSnapshotStore()

    private var snapshots: [MathRenderKey: MathSnapshot] = [:]
    private var failedKeys: Set<MathRenderKey> = []
    private var waiters: [MathRenderKey: [(id: UUID, continuation: CheckedContinuation<MathSnapshot?, Never>)]] = [:]

    private var pending: [MathRenderKey] = []
    private var pendingSet: Set<MathRenderKey> = []
    private var isProcessing = false
    private var webView: WKWebView?
    private var pageReady = false
    private var readyContinuations: [CheckedContinuation<Void, Never>] = []
    private var keyOrder: [MathRenderKey] = []
    private let diskDirectory: URL?
    private let legacyDiskDirectory: URL?
    private static let maxCached = 400
    private nonisolated static let maxDiskEntries = 500

    private struct PlaceholderCacheKey: Hashable {
        var width: Int
        var height: Int
        var baseline: Int
        var isDark: Bool
    }

    private struct DiskMetadata: Codable, Sendable {
        var width: CGFloat
        var height: CGFloat
        var baselineOffset: CGFloat
        var scale: CGFloat
    }

    private static var placeholderCache: [PlaceholderCacheKey: MathSnapshot] = [:]

    private override init() {
        let fm = FileManager.default
        if let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            var dir = support.appendingPathComponent("MathSnapshots", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
            self.diskDirectory = dir
        } else {
            self.diskDirectory = nil
        }
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            self.legacyDiskDirectory = caches.appendingPathComponent("MathSnapshots", isDirectory: true)
        } else {
            self.legacyDiskDirectory = nil
        }
        super.init()
    }

    func hasFailed(_ key: MathRenderKey) -> Bool {
        failedKeys.contains(key)
    }

    func cachedSnapshot(for key: MathRenderKey) -> MathSnapshot? {
        if let cached = snapshots[key] { return cached }
        guard !failedKeys.contains(key), let loaded = loadFromDisk(for: key) else { return nil }
        storeInMemory(loaded, for: key)
        return loaded
    }

    /// Returns a sized soft-tinted capsule placeholder matching the conservative visual footprint of `key`
    /// so inline formulas never wrap surrounding paragraph lines downward after KaTeX finishes rendering.
    static func placeholderSnapshot(for key: MathRenderKey) -> MathSnapshot {
        let footprint = MathPlaceholderMetrics.inlineFootprint(latex: key.latex, fontSize: Double(key.fontSize))
        let width = CGFloat(footprint.width)
        let height = CGFloat(footprint.height)
        let baselineOffset = CGFloat(footprint.baselineOffset)
        let cacheKey = PlaceholderCacheKey(
            width: Int(width),
            height: Int(height),
            baseline: Int(baselineOffset),
            isDark: key.isDark
        )
        if let existing = placeholderCache[cacheKey] { return existing }

        let size = CGSize(width: width, height: height)
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        let traits = UITraitCollection(userInterfaceStyle: key.isDark ? .dark : .light)
        let resolvedFill = UIColor.secondarySystemFill.resolvedColor(with: traits)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: max(1.5, height * 0.12))
            let radius = min(6, rect.height / 2)
            let fill = resolvedFill.withAlphaComponent(key.isDark ? 0.55 : 0.72)
            fill.setFill()
            UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
            _ = ctx
        }
        let snapshot = MathSnapshot(image: image, size: size, baselineOffset: baselineOffset)
        if placeholderCache.count > 96 { placeholderCache.removeAll() }
        placeholderCache[cacheKey] = snapshot
        return snapshot
    }

    private func storeInMemory(_ snap: MathSnapshot, for key: MathRenderKey) {
        if snapshots[key] == nil {
            if keyOrder.count >= Self.maxCached {
                let evicted = keyOrder.removeFirst()
                snapshots.removeValue(forKey: evicted)
            }
            keyOrder.append(key)
        }
        snapshots[key] = snap
    }

    private static func diskStem(for key: MathRenderKey) -> String {
        let fontBucket = Int((key.fontSize * 10).rounded())
        let payload = "v3|\(key.displayMode ? 1 : 0)|\(fontBucket)|\(key.isDark ? 1 : 0)|\(key.isMuted ? 1 : 0)|\(key.latex)"
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func loadFromDisk(for key: MathRenderKey) -> MathSnapshot? {
        let stem = Self.diskStem(for: key)
        for directory in [diskDirectory, legacyDiskDirectory].compactMap({ $0 }) {
            let metaURL = directory.appendingPathComponent("\(stem).json")
            let pngURL = directory.appendingPathComponent("\(stem).png")
            if let metaData = try? Data(contentsOf: metaURL),
               let meta = try? JSONDecoder().decode(DiskMetadata.self, from: metaData),
               let pngData = try? Data(contentsOf: pngURL),
               let image = UIImage(data: pngData, scale: max(1, meta.scale)) {
                return MathSnapshot(
                    image: image,
                    size: CGSize(width: meta.width, height: meta.height),
                    baselineOffset: meta.baselineOffset
                )
            }
        }
        return nil
    }

    private func persistToDisk(_ snap: MathSnapshot, for key: MathRenderKey) {
        guard let diskDirectory, let pngData = snap.image.pngData() else { return }
        let stem = Self.diskStem(for: key)
        let meta = DiskMetadata(
            width: snap.size.width,
            height: snap.size.height,
            baselineOffset: snap.baselineOffset,
            scale: snap.image.scale
        )
        guard let metaData = try? JSONEncoder().encode(meta) else { return }
        Task.detached(priority: .userInitiated) {
            let metaURL = diskDirectory.appendingPathComponent("\(stem).json")
            let pngURL = diskDirectory.appendingPathComponent("\(stem).png")
            try? pngData.write(to: pngURL, options: .atomic)
            try? metaData.write(to: metaURL, options: .atomic)
            Self.pruneDiskCacheIfNeeded(in: diskDirectory)
        }
    }

    nonisolated private static func pruneDiskCacheIfNeeded(in directory: URL) {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else {
            return
        }
        let pngs = urls.filter { $0.pathExtension == "png" }
        guard pngs.count > maxDiskEntries else { return }
        let sorted = pngs.sorted { lhs, rhs in
            let lDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lDate < rDate
        }
        for url in sorted.prefix(pngs.count - maxDiskEntries + 50) {
            try? FileManager.default.removeItem(at: url)
            let metaURL = url.deletingPathExtension().appendingPathExtension("json")
            try? FileManager.default.removeItem(at: metaURL)
        }
    }

    func renderSnapshot(for key: MathRenderKey) async -> MathSnapshot? {
        if let cached = cachedSnapshot(for: key) { return cached }
        let trimmed = key.latex.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !failedKeys.contains(key), !Task.isCancelled else { return nil }

        let waiterId = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if let cached = cachedSnapshot(for: key) {
                    continuation.resume(returning: cached)
                    return
                }
                if failedKeys.contains(key) || Task.isCancelled {
                    continuation.resume(returning: nil)
                    return
                }
                waiters[key, default: []].append((id: waiterId, continuation: continuation))
                enqueueIfNeeded(key)
            }
        } onCancel: {
            Task { @MainActor in
                self.cancelWaiter(id: waiterId, for: key)
            }
        }
    }

    // MARK: - Queue & Offscreen WebView

    private func enqueueIfNeeded(_ key: MathRenderKey) {
        guard !pendingSet.contains(key) else { return }
        pending.append(key)
        pendingSet.insert(key)
        if !isProcessing {
            isProcessing = true
            Task { [weak self] in
                await self?.drainQueue()
            }
        }
    }

    private func cancelWaiter(id: UUID, for key: MathRenderKey) {
        guard var list = waiters[key],
              let idx = list.firstIndex(where: { $0.id == id }) else { return }
        let removed = list.remove(at: idx)
        if list.isEmpty {
            waiters.removeValue(forKey: key)
        } else {
            waiters[key] = list
        }
        removed.continuation.resume(returning: nil)
    }

    private func resumeWaiters(for key: MathRenderKey, with snapshot: MathSnapshot?) {
        guard let list = waiters.removeValue(forKey: key) else { return }
        for waiter in list {
            waiter.continuation.resume(returning: snapshot)
        }
    }

    private func drainQueue() async {
        defer { isProcessing = false }
        while !pending.isEmpty {
            let key = pending.removeFirst()
            pendingSet.remove(key)
            if let cached = cachedSnapshot(for: key) {
                resumeWaiters(for: key, with: cached)
                continue
            }
            if failedKeys.contains(key) {
                resumeWaiters(for: key, with: nil)
                continue
            }
            guard waiters[key] != nil else { continue }
            if let snap = await render(key) {
                storeInMemory(snap, for: key)
                persistToDisk(snap, for: key)
                resumeWaiters(for: key, with: snap)
            } else {
                if failedKeys.count >= Self.maxCached { failedKeys.removeAll() }
                failedKeys.insert(key)
                resumeWaiters(for: key, with: nil)
            }
        }
    }

    private func ensureLoadedWebView() async -> WKWebView? {
        if let webView, pageReady { return webView }
        if webView == nil {
            let config = WKWebViewConfiguration()
            config.suppressesIncrementalRendering = false
            let view = WKWebView(frame: CGRect(x: -4000, y: -4000, width: 1200, height: 600), configuration: config)
            view.isOpaque = false
            view.backgroundColor = .clear
            view.scrollView.backgroundColor = .clear
            view.scrollView.isScrollEnabled = false
            view.scrollView.contentInsetAdjustmentBehavior = .never
            view.scrollView.automaticallyAdjustsScrollIndicatorInsets = false
            view.scrollView.contentInset = .zero
            view.scrollView.scrollIndicatorInsets = .zero
            view.scrollView.contentOffset = .zero
            view.insetsLayoutMarginsFromSafeArea = false
            view.isUserInteractionEnabled = false
            view.accessibilityElementsHidden = true
            view.navigationDelegate = self
            attachOffscreen(view)
            self.webView = view

            let html = """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1.0">
              <link rel="stylesheet" href="katex.min.css">
              <script src="katex.min.js"></script>
              <style>
                html, body {
                  margin: 0;
                  padding: 0;
                  background: transparent;
                  overflow: visible;
                }
                #stage {
                  position: fixed;
                  top: 12px;
                  left: 12px;
                  display: inline-block;
                  white-space: nowrap;
                }
                #stage.inline-math {
                  padding: 2px 10px;
                  line-height: 1;
                }
                #stage.inline-math .katex {
                  font-size: 1.0em !important;
                  line-height: 1 !important;
                }
                #stage.display-math {
                  padding: 3px 6px;
                }
                #target {
                  display: inline;
                }
                .katex-display {
                  margin: 0 !important;
                  text-align: left !important;
                }
                #probe {
                  display: inline-block;
                  width: 0;
                  height: 0;
                  overflow: hidden;
                  vertical-align: baseline;
                }
              </style>
            </head>
            <body>
              <div id="stage"><span id="target"></span><span id="probe"></span></div>
              <script>
                window.__renderMath = async function(tex, displayMode, fontSize, color) {
                  if (typeof katex === 'undefined') {
                    return { ok: false, error: 'katex missing' };
                  }
                  const stage = document.getElementById('stage');
                  const target = document.getElementById('target');
                  const probe = document.getElementById('probe');
                  stage.className = displayMode ? 'display-math' : 'inline-math';
                  stage.style.fontSize = fontSize + 'px';
                  stage.style.color = color;
                  target.innerHTML = '';
                  try {
                    katex.render(tex, target, {
                      displayMode: displayMode,
                      throwOnError: true,
                      strict: false
                    });
                  } catch (e) {
                    return { ok: false, error: String(e) };
                  }
                  if (document.fonts) {
                    if (document.fonts.load) {
                      await Promise.all([
                        document.fonts.load('400 ' + fontSize + 'px KaTeX_Main'),
                        document.fonts.load('italic 400 ' + fontSize + 'px KaTeX_Math')
                      ]).catch(() => {});
                    }
                    if (document.fonts.ready) {
                      await document.fonts.ready;
                    }
                  }
                  void stage.offsetHeight;
                  await new Promise(r => setTimeout(r, displayMode ? 32 : 16));
                  const sr = stage.getBoundingClientRect();
                  const pr = probe.getBoundingClientRect();
                  let minLeft = sr.left, minTop = sr.top, maxRight = sr.right, maxBottom = sr.bottom;
                  const katexHtml = target.querySelector('.katex-html');
                  if (katexHtml) {
                    for (const el of katexHtml.querySelectorAll('span')) {
                      const r = el.getBoundingClientRect();
                      if (r.width > 0 && r.height > 0) {
                        if (r.left < minLeft) minLeft = r.left;
                        if (r.top < minTop) minTop = r.top;
                        if (r.right > maxRight) maxRight = r.right;
                        if (r.bottom > maxBottom) maxBottom = r.bottom;
                      }
                    }
                  }
                  const x = Math.max(0, Math.floor(minLeft));
                  const y = Math.max(0, Math.floor(minTop));
                  const w = Math.ceil(maxRight - x) + 2;
                  const h = Math.ceil(maxBottom - y);
                  const depth = displayMode ? 0 : Math.max(0, (y + h) - pr.bottom);
                  return { ok: true, x: x, y: y, width: w, height: h, depth: depth };
                };
              </script>
            </body>
            </html>
            """
            view.loadHTMLString(html, baseURL: Bundle.main.resourceURL)
        }
        if !pageReady {
            await withCheckedContinuation { continuation in
                readyContinuations.append(continuation)
            }
        }
        return pageReady ? webView : nil
    }

    private func attachOffscreen(_ view: WKWebView) {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            if let window = windowScene.windows.first(where: \.isKeyWindow) ?? windowScene.windows.first {
                window.addSubview(view)
                return
            }
        }
    }

    private func resetWebView() {
        webView?.removeFromSuperview()
        webView = nil
        pageReady = false
        let waiting = readyContinuations
        readyContinuations.removeAll()
        waiting.forEach { $0.resume() }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            self.pageReady = true
            let waiting = self.readyContinuations
            self.readyContinuations.removeAll()
            waiting.forEach { $0.resume() }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.resetWebView() }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in self.resetWebView() }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in self.resetWebView() }
    }

    private func render(_ key: MathRenderKey) async -> MathSnapshot? {
        guard let webView = await ensureLoadedWebView() else { return nil }
        if webView.superview == nil { attachOffscreen(webView) }

        let colorHex: String = if key.isMuted {
            key.isDark ? "#9CA3AF" : "#5E6573"
        } else {
            key.isDark ? "#F9FAFB" : "#0F1115"
        }
        let js = "return await window.__renderMath(tex, displayMode, fontSize, color);"
        let args: [String: Any] = [
            "tex": key.latex,
            "displayMode": key.displayMode,
            "fontSize": Double(key.fontSize),
            "color": colorHex,
        ]
        guard let raw = try? await webView.callAsyncJavaScript(js, arguments: args, in: nil, contentWorld: .page) as? [String: Any],
              let ok = raw["ok"] as? Bool, ok,
              let width = raw["width"] as? Double,
              let height = raw["height"] as? Double,
              width > 0, height > 0 else {
            return nil
        }

        let x = max(0, (raw["x"] as? Double) ?? 0)
        let y = max(0, (raw["y"] as? Double) ?? 0)
        let depth = (raw["depth"] as? Double) ?? 0
        let cappedWidth = min(width, 2000)
        let cappedHeight = min(height, 1200)
        let requiredW = max(1200, x + cappedWidth + 16)
        let requiredH = max(600, y + cappedHeight + 16)
        if webView.frame.width < requiredW || webView.frame.height < requiredH {
            webView.frame = CGRect(x: -4000, y: -4000, width: requiredW, height: requiredH)
            webView.layoutIfNeeded()
        }
        try? await Task.sleep(for: .milliseconds(key.displayMode ? 35 : 16))
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.contentOffset = .zero
        let inset = webView.scrollView.adjustedContentInset

        let config = WKSnapshotConfiguration()
        config.rect = CGRect(
            x: x + Double(inset.left),
            y: y + Double(inset.top),
            width: cappedWidth,
            height: cappedHeight
        )
        config.snapshotWidth = NSNumber(value: cappedWidth)
        config.afterScreenUpdates = true

        guard let rawImage = try? await webView.takeSnapshot(configuration: config) else { return nil }
        _ = try? await webView.evaluateJavaScript("document.getElementById('target').innerHTML = '';")
        let image: UIImage
        let finalWidth: CGFloat
        if let cgImage = rawImage.cgImage {
            let actualScale = max(1, CGFloat(cgImage.width) / CGFloat(cappedWidth))
            if !key.displayMode, let (trimmedCG, trimmedWidth) = Self.trimHorizontalTransparentPadding(from: cgImage, scale: actualScale) {
                image = UIImage(cgImage: trimmedCG, scale: actualScale, orientation: .up)
                finalWidth = trimmedWidth
            } else {
                image = UIImage(cgImage: cgImage, scale: actualScale, orientation: .up)
                finalWidth = CGFloat(cappedWidth)
            }
        } else {
            image = rawImage
            finalWidth = CGFloat(cappedWidth)
        }
        return MathSnapshot(
            image: image,
            size: CGSize(width: finalWidth, height: cappedHeight),
            baselineOffset: key.displayMode ? 0 : -CGFloat(depth)
        )
    }

    private static func trimHorizontalTransparentPadding(from cgImage: CGImage, scale: CGFloat) -> (CGImage, CGFloat)? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 4, height > 0, scale > 0 else { return nil }

        let bytesPerRow = width * 4
        var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let context = CGContext(
            data: &buffer,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return nil }

        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var minX = width
        var maxX = -1
        for x in 0..<width {
            var hasOpaquePixel = false
            for y in 0..<height {
                if buffer[y * bytesPerRow + x * 4 + 3] > 4 {
                    hasOpaquePixel = true
                    break
                }
            }
            if hasOpaquePixel {
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
        }
        guard maxX >= minX else { return nil }

        let leftCrop = max(0, minX - 1)
        let rightCrop = min(width, maxX + 2)
        let cropWidth = rightCrop - leftCrop
        guard cropWidth > 0, cropWidth < width,
              let cropped = cgImage.cropping(to: CGRect(x: leftCrop, y: 0, width: cropWidth, height: height)) else {
            return nil
        }
        return (cropped, CGFloat(cropWidth) / scale)
    }
}
