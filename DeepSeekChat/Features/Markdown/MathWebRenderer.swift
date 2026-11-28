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
final class MathSnapshotStore: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let shared = MathSnapshotStore()

    private var snapshots: [MathRenderKey: MathSnapshot] = [:]
    private var failedKeys: Set<MathRenderKey> = []
    private var waiters: [MathRenderKey: [(id: UUID, continuation: CheckedContinuation<MathSnapshot?, Never>)]] = [:]

    private var pending: [MathRenderKey] = []
    private var pendingSet: Set<MathRenderKey> = []
    private var isProcessing = false
    private var webView: WKWebView?
    private var didAllowInitialLoad = false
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
        let fill = key.isDark
            ? UIColor(red: 0.86, green: 0.89, blue: 0.96, alpha: 0.08)
            : UIColor(red: 0.47, green: 0.50, blue: 0.56, alpha: 0.08)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 0.5, dy: max(2.0, height * 0.16))
            let radius = min(5, rect.height / 2)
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

    /// Formulas laid out and snapshotted together; bounded so one snapshot stays a reasonable size.
    private static let maxBatchSize = 16
    private static let maxBatchHeight: Double = 3600

    private func drainQueue() async {
        defer { isProcessing = false }
        while !pending.isEmpty {
            var batch: [MathRenderKey] = []
            while !pending.isEmpty, batch.count < Self.maxBatchSize {
                let key = pending.removeFirst()
                pendingSet.remove(key)
                if let cached = cachedSnapshot(for: key) {
                    resumeWaiters(for: key, with: cached)
                } else if failedKeys.contains(key) {
                    resumeWaiters(for: key, with: nil)
                } else if waiters[key] != nil {
                    batch.append(key)
                }
            }
            guard !batch.isEmpty else { continue }
            let results = await renderBatch(batch)
            for (key, snap) in zip(batch, results) {
                if let snap {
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
    }

    /// Loads KaTeX into the offscreen web view ahead of the first formula (about 2 s on a cold start).
    func prewarm() {
        guard webView == nil else { return }
        Task { _ = await ensureLoadedWebView() }
    }

    private func ensureLoadedWebView() async -> WKWebView? {
        if let webView, pageReady { return webView }
        if webView == nil {
            let html = """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              <meta name="viewport" content="width=device-width, initial-scale=1.0">
              <meta http-equiv="Content-Security-Policy" content="\(WebRenderSecurity.katexCSP)">
              <link rel="stylesheet" href="katex.min.css">
              <script src="katex.min.js"></script>
              <style>
                html, body {
                  margin: 0;
                  padding: 0;
                  background: transparent;
                  overflow: visible;
                }
                #batch {
                  position: absolute;
                  top: 12px;
                  left: 12px;
                }
                .row {
                  display: block;
                  width: max-content;
                  margin-bottom: 12px;
                }
                .stage {
                  display: inline-block;
                  white-space: nowrap;
                }
                .stage.inline-math {
                  padding: 2px 10px;
                  line-height: 1;
                }
                .stage.inline-math .katex {
                  font-size: 1.0em !important;
                  line-height: 1 !important;
                }
                .stage.display-math {
                  padding: 3px 6px;
                }
                .target {
                  display: inline;
                }
                .katex-display {
                  margin: 0 !important;
                  text-align: left !important;
                }
                .probe {
                  display: inline-block;
                  width: 0;
                  height: 0;
                  overflow: hidden;
                  vertical-align: baseline;
                }
              </style>
            </head>
            <body>
              <div id="batch"></div>
              <script>
                // Renders several formulas in one layout pass so they share one font wait and one snapshot.
                // Each item sits on its own row; returned rects are in page coordinates.
                window.__renderBatch = async function(items) {
                  if (typeof katex === 'undefined') {
                    return items.map(() => ({ ok: false, error: 'katex missing' }));
                  }
                  const batch = document.getElementById('batch');
                  batch.innerHTML = '';
                  const rows = items.map((item) => {
                    const row = document.createElement('div');
                    row.className = 'row';
                    const stage = document.createElement('span');
                    stage.className = 'stage ' + (item.displayMode ? 'display-math' : 'inline-math');
                    stage.style.fontSize = item.fontSize + 'px';
                    stage.style.color = item.color;
                    const target = document.createElement('span');
                    target.className = 'target';
                    const probe = document.createElement('span');
                    probe.className = 'probe';
                    stage.appendChild(target);
                    stage.appendChild(probe);
                    row.appendChild(stage);
                    batch.appendChild(row);
                    try {
                      katex.render(item.tex, target, { displayMode: item.displayMode, throwOnError: true, strict: false });
                      return { stage, target, probe, ok: true };
                    } catch (e) {
                      row.style.display = 'none';
                      return { ok: false, error: String(e) };
                    }
                  });
                  if (document.fonts) {
                    const sizes = [...new Set(items.map((i) => i.fontSize))];
                    await Promise.all(sizes.flatMap((size) => [
                      document.fonts.load('400 ' + size + 'px KaTeX_Main'),
                      document.fonts.load('italic 400 ' + size + 'px KaTeX_Math')
                    ])).catch(() => {});
                    if (document.fonts.ready) { await document.fonts.ready; }
                  }
                  void batch.offsetHeight;
                  await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
                  return rows.map((row) => {
                    if (!row.ok) { return { ok: false, error: row.error }; }
                    const sr = row.stage.getBoundingClientRect();
                    const pr = row.probe.getBoundingClientRect();
                    let minLeft = sr.left, minTop = sr.top, maxRight = sr.right, maxBottom = sr.bottom;
                    const katexHtml = row.target.querySelector('.katex-html');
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
                    const displayMode = row.stage.classList.contains('display-math');
                    const depth = displayMode ? 0 : Math.max(0, (y + h) - pr.bottom);
                    return { ok: true, x: x, y: y, width: w, height: h, depth: depth };
                  });
                };
                window.__clearBatch = function() { document.getElementById('batch').innerHTML = ''; };
              </script>
            </body>
            </html>
            """

            let config = WKWebViewConfiguration()
            config.suppressesIncrementalRendering = false
            config.websiteDataStore = .nonPersistent()
            config.setURLSchemeHandler(
                OfflineBundleSchemeHandler(
                    pageFilename: WebRenderSecurity.katexPageFilename,
                    html: html,
                    csp: WebRenderSecurity.katexCSP
                ),
                forURLScheme: WebRenderSecurity.scheme
            )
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
            view.uiDelegate = self
            attachOffscreen(view)
            self.didAllowInitialLoad = false
            self.webView = view
            view.load(URLRequest(url: WebRenderSecurity.katexPageURL))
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
        didAllowInitialLoad = false
        pageReady = false
        let waiting = readyContinuations
        readyContinuations.removeAll()
        waiting.forEach { $0.resume() }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        MainActor.assumeIsolated {
            let isMainFrame = navigationAction.targetFrame?.isMainFrame == true
            let isInitialOther = navigationAction.navigationType == .other
            if !self.didAllowInitialLoad,
               isMainFrame,
               isInitialOther,
               navigationAction.request.url == WebRenderSecurity.katexPageURL {
                self.didAllowInitialLoad = true
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

#if DEBUG
    func verifyFontsLoaded() async -> [String] {
        guard let webView = await ensureLoadedWebView() else { return [] }
        if webView.superview == nil { attachOffscreen(webView) }
        let js = """
        if (!document.fonts) return [];
        await Promise.all([
          document.fonts.load('400 16px KaTeX_Main'),
          document.fonts.load('italic 400 16px KaTeX_Math')
        ]).catch(() => {});
        await document.fonts.ready;
        const families = [];
        for (const f of document.fonts) {
          if (f.status === 'loaded' && !families.includes(f.family)) {
            families.push(f.family);
          }
        }
        return families;
        """
        return (try? await webView.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page) as? [String]) ?? []
    }
#endif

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

    private struct BatchRect {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
        var depth: Double
    }

    /// Renders up to `maxBatchSize` formulas with one layout pass and one snapshot, then crops each one.
    /// Returns one entry per key (nil = KaTeX error or snapshot failure).
    private func renderBatch(_ keys: [MathRenderKey]) async -> [MathSnapshot?] {
        var results = [MathSnapshot?](repeating: nil, count: keys.count)
        guard let webView = await ensureLoadedWebView() else { return results }
        if webView.superview == nil { attachOffscreen(webView) }

        let items: [[String: Any]] = keys.map { key in
            let color: String = if key.isMuted {
                key.isDark ? "#9CA3AF" : "#5E6573"
            } else {
                key.isDark ? "#F9FAFB" : "#0F1115"
            }
            return ["tex": key.latex, "displayMode": key.displayMode, "fontSize": Double(key.fontSize), "color": color]
        }
        // Rows are stacked vertically, so the web view must be tall enough before layout is measured.
        let estimatedHeight = keys.reduce(0.0) { $0 + Double($1.fontSize) * ($1.displayMode ? 6 : 3) + 12 } + 40
        let layoutHeight = min(max(600, estimatedHeight), Self.maxBatchHeight + 200)
        if webView.frame.height < layoutHeight {
            webView.frame = CGRect(x: -4000, y: -4000, width: max(webView.frame.width, 1200), height: layoutHeight)
            webView.layoutIfNeeded()
        }

        guard let raw = try? await webView.callAsyncJavaScript(
            "return await window.__renderBatch(items);", arguments: ["items": items], in: nil, contentWorld: .page
        ) as? [[String: Any]], raw.count == keys.count else {
            return results
        }
        let rects: [BatchRect?] = raw.map { entry in
            guard (entry["ok"] as? Bool) == true,
                  let width = entry["width"] as? Double, let height = entry["height"] as? Double,
                  width > 0, height > 0 else { return nil }
            return BatchRect(x: max(0, (entry["x"] as? Double) ?? 0), y: max(0, (entry["y"] as? Double) ?? 0),
                             width: min(width, 2000), height: min(height, 1200),
                             depth: (entry["depth"] as? Double) ?? 0)
        }
        let valid = rects.compactMap { $0 }
        guard !valid.isEmpty else { return results }

        let unionWidth = valid.map { $0.x + $0.width }.max() ?? 0
        let unionHeight = valid.map { $0.y + $0.height }.max() ?? 0
        let requiredW = max(1200, unionWidth + 16)
        let requiredH = max(600, unionHeight + 16)
        if webView.frame.width < requiredW || webView.frame.height < requiredH {
            webView.frame = CGRect(x: -4000, y: -4000, width: max(webView.frame.width, requiredW),
                                   height: max(webView.frame.height, requiredH))
            webView.layoutIfNeeded()
        }
        webView.scrollView.contentOffset = .zero

        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: unionWidth, height: unionHeight)
        config.snapshotWidth = NSNumber(value: unionWidth)
        config.afterScreenUpdates = true
        let snapshot = try? await webView.takeSnapshot(configuration: config)
        _ = try? await webView.evaluateJavaScript("window.__clearBatch();")
        guard let sheet = snapshot?.cgImage else { return results }
        let scale = max(1, CGFloat(sheet.width) / CGFloat(unionWidth))

        for (index, rect) in rects.enumerated() {
            guard let rect else { continue }
            let key = keys[index]
            let pixelRect = CGRect(x: rect.x * scale, y: rect.y * scale,
                                   width: rect.width * scale, height: rect.height * scale).integral
            guard let cropped = sheet.cropping(to: pixelRect) else { continue }
            let image: UIImage
            let finalWidth: CGFloat
            if !key.displayMode, let (trimmed, trimmedWidth) = Self.trimHorizontalTransparentPadding(from: cropped, scale: scale) {
                image = UIImage(cgImage: trimmed, scale: scale, orientation: .up)
                finalWidth = trimmedWidth
            } else {
                image = UIImage(cgImage: cropped, scale: scale, orientation: .up)
                finalWidth = CGFloat(rect.width)
            }
            results[index] = MathSnapshot(
                image: image,
                size: CGSize(width: finalWidth, height: rect.height),
                baselineOffset: key.displayMode ? 0 : -CGFloat(rect.depth)
            )
        }
        return results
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
