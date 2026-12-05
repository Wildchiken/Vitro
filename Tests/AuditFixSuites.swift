import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Regressions for the privacy and bug audit of 1.1.0.

func testImportedNamesStayInsideTheirFolder() async throws {
    for bad in ["", ".", "..", "../x", "a/b", "a\\b", "nul\0", String(repeating: "a", count: 300)] {
        try check(!SafePath.isComponent(bad), "unsafe component accepted: \(bad.prefix(20))")
    }
    for good in ["file-abc123", "6F9619FF-8B86-D011-B42D-00C04FC964FF", "报告.pdf"] {
        try check(SafePath.isComponent(good), "safe component rejected: \(good)")
    }
    try checkEqual(SafePath.fileName("../../Library/evil.plist"), ".._.._Library_evil.plist")
    try checkEqual(SafePath.fileName(".."), "file")
    try check(SafePath.fileName(String(repeating: "长", count: 200) + ".pdf").hasSuffix(".pdf"), "extension kept")

    let replaced = try HistoryArchive.Format.fileId("../../../Library/Preferences/x.plist")
    try check(SafePath.isComponent(replaced), "a traversal id is replaced: \(replaced)")
    try checkEqual(try HistoryArchive.Format.fileId("../../../Library/Preferences/x.plist"), replaced, "stable")
    let named = try HistoryArchive.Format.fileId("")
    try check(SafePath.isComponent(named), "an empty id gets a name")

    let base = FileManager.default.temporaryDirectory.appendingPathComponent("safe-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let root = base.appendingPathComponent("ChatData", isDirectory: true)
    let victim = base.appendingPathComponent("victim.txt")
    try Data("keep".utf8).write(to: victim)
    let repository = SessionRepository(root: root)

    // Written through "files/../../victim.txt" before the fix; deleting the chat then removed it.
    let escape = FileAttachment(id: "../../victim.txt", serverId: nil, name: "a.txt", size: 1, isImage: false,
                                mimeType: "text/plain")
    let session = Session(id: "s1", title: "t", createdAt: Date(), updatedAt: Date(),
                          messages: [.user(makeUser(id: "u1", content: "hi", files: [escape]))], rootMessageId: "u1")
    _ = try await repository.replaceAll(sessions: [session], files: [StoredFile(id: escape.id, data: Data("evil".utf8))])
    try checkEqual(try String(contentsOf: victim, encoding: .utf8), "keep", "import must not write outside")
    try await repository.save(session, files: [StoredFile(id: "../../other.txt", data: Data("x".utf8))])
    try check(!FileManager.default.fileExists(atPath: base.appendingPathComponent("other.txt").path), "save escaped")
    let loaded = await repository.loadFile(escape.id)
    try check(loaded == nil, "load must not read outside")
    try await repository.delete("s1")
    try check(FileManager.default.fileExists(atPath: victim.path), "delete must not remove outside")
}

func testAPIRequestsAreNotCachedOrRedirectedElsewhere() throws {
    let configuration = DeepSeekAPI.makeConfiguration()
    try check(configuration.urlCache == nil, "API requests must not reach a disk cache")
    try checkEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)

    func allowed(_ from: String, _ to: String) -> Bool {
        DeepSeekAPI.allowsRedirect(from: URL(string: from), to: URL(string: to))
    }
    try check(allowed("https://api.example.com/models", "https://api.example.com/v2/models"), "same host")
    try check(allowed("https://API.example.com/a", "https://api.example.com:443/a"), "default port")
    try check(allowed("http://gateway.example.com/a", "https://gateway.example.com/a"), "https upgrade")
    try check(!allowed("https://api.example.com/a", "https://evil.example.net/a"), "other host")
    try check(!allowed("https://api.example.com/a", "http://api.example.com/a"), "downgrade")
    try check(!allowed("https://api.example.com/a", "https://api.example.com:8443/a"), "other port")

    func origin(_ value: String) -> String { APIConfig(baseURL: value, apiKey: "k").origin }
    try checkEqual(origin("api.example.com/v1"), "https://api.example.com")
    try checkEqual(origin("localhost:8080"), "http://localhost:8080")
    try checkEqual(origin("127.0.0.1:9"), "http://127.0.0.1:9")
    try checkEqual(origin("http://192.0.2.1"), "http://192.0.2.1")
    try checkEqual(origin("[::1]:80/v1"), "http://[::1]:80")
    for remote in ["localhost.example.com", "127.0.0.1.example.com", "localhost@example.com"] {
        try checkEqual(origin(remote), "https://\(remote)", "not this device")
    }

    try checkEqual(try DeepSeekAPI.modelIDs(from: Data(#"{"data":[{"id":"b"},{"id":"a"},{"id":""}]}"#.utf8)), ["a", "b"])
    for page in ["<!doctype html><html></html>", #"{"ok":true}"#, ""] {
        do {
            _ = try DeepSeekAPI.modelIDs(from: Data(page.utf8))
            throw TestFailure(description: "A page that is not a model list must fail verification: \(page)")
        } catch is APIError {}
    }
}

private func photoWithLocation(_ type: UTType) throws -> Data {
    let context = try checkNotNil(CGContext(data: nil, width: 32, height: 24, bitsPerComponent: 8, bytesPerRow: 0,
                                            space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue), "context")
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 24))
    let image = try checkNotNil(context.makeImage(), "image")
    let data = NSMutableData()
    let destination = try checkNotNil(
        CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil), "destination")
    let gps: [CFString: Any] = [
        kCGImagePropertyGPSLatitude: 35.01, kCGImagePropertyGPSLatitudeRef: "N",
        kCGImagePropertyGPSLongitude: 135.76, kCGImagePropertyGPSLongitudeRef: "E",
    ]
    CGImageDestinationAddImage(destination, image,
                               [kCGImagePropertyGPSDictionary: gps, kCGImagePropertyOrientation: 6] as CFDictionary)
    try check(CGImageDestinationFinalize(destination), "finalize")
    return data as Data
}

private func source(_ data: Data) throws -> CGImageSource {
    try checkNotNil(CGImageSourceCreateWithData(data as CFData, nil), "readable image")
}

func testPhotoLocationIsRemoved() throws {
    func orientation(_ data: Data) throws -> Int? {
        let properties = CGImageSourceCopyPropertiesAtIndex(try source(data), 0, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyOrientation] as? Int
    }
    func pixels(_ data: Data) throws -> Data {
        let image = try checkNotNil(CGImageSourceCreateImageAtIndex(try source(data), 0, nil), "decode")
        return try checkNotNil(image.dataProvider?.data, "pixels") as Data
    }
    for type in [UTType.jpeg, .png] {
        let original = try photoWithLocation(type)
        let before = try source(original)
        try check(SharedImageNormalizer.hasLocation(before), "\(type.identifier) fixture carries GPS")
        try checkEqual(try orientation(original), 6, "fixture orientation")
        let clean = try checkNotNil(SharedImageNormalizer.removingLocation(from: original), "\(type.identifier) rewrite")
        let after = try source(clean)
        try check(!SharedImageNormalizer.hasLocation(after), "\(type.identifier): GPS removed")
        try checkEqual(try orientation(clean), 6, "\(type.identifier): orientation kept")
        try checkEqual(try pixels(clean), try pixels(original), "\(type.identifier): pixels untouched")
    }
    let plain = Data([1, 2, 3])
    try checkEqual(SharedImageNormalizer.removingLocation(from: plain), plain, "no location: unchanged")

    let original = try photoWithLocation(.jpeg)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("gps-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let fromData = try checkNotNil(SharedImageNormalizer.normalizeData(
        original, suggestedName: "photo", fallbackIndex: 0, destinationDirectory: directory), "from data")
    let input = directory.appendingPathComponent("in.jpg")
    try original.write(to: input)
    let fromFile = try checkNotNil(SharedImageNormalizer.normalizeFile(
        at: input, suggestedName: "photo", fallbackIndex: 0, destinationDirectory: directory), "from file")
    for result in [fromData, fromFile] {
        let stored = try Data(contentsOf: result.fileURL)
        let written = try source(stored)
        try check(!SharedImageNormalizer.hasLocation(written), "normalized photo keeps no GPS")
        try checkEqual(try orientation(stored), 6, "normalized photo keeps its orientation")
        try checkEqual(result.byteSize, Int64(stored.count))
    }
}

func testClearedLocationIsNotReplayed() throws {
    let stored = "2026-12-01,星期二,中国 浙江, 杭州,Web,zh-CN"
    let unset = "2026-12-05,星期六,,Web,zh-CN"
    try checkEqual(LatestReminder.replacingPlace(in: stored, with: unset), "2026-12-01,星期二,,Web,zh-CN")
    try checkEqual(LatestReminder.replacingPlace(in: "junk", with: unset), unset)

    var reply = makeAssistant(id: "a1", text: "ok", parentId: "u1")
    reply.latestReminder = stored
    let history: [Message] = [.user(makeUser(id: "u1", content: "q")), .assistant(reply)]
    let messages = ReplyLogic.requestMessages(history: history, question: makeUser(id: "u2", content: "next"),
                                              thinking: false, latestReminder: unset)
    let encoded = String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
    try check(!encoded.contains("杭州"), "the old place must not be sent again: \(encoded)")
}

func testEarlierImagesAreLeftOutForTextOnlyModels() throws {
    let image = FileAttachment(id: "f1", serverId: "server-1", name: "a.png", size: 1, isImage: true, mimeType: "image/png")
    let history: [Message] = [.user(makeUser(id: "u1", content: "look", files: [image])),
                              .assistant(makeAssistant(id: "a1", text: "ok", parentId: "u1"))]
    func encoded(images: Bool) throws -> String {
        let messages = ReplyLogic.requestMessages(history: history, question: makeUser(id: "u2", content: "again"),
                                                  thinking: false, latestReminder: nil, images: images)
        return String(decoding: try JSONEncoder().encode(messages), as: UTF8.self)
    }
    let withImage = try encoded(images: true), without = try encoded(images: false)
    try check(withImage.contains("server-1"), "image sent to a model that reads images")
    try check(!without.contains("server-1"), "image left out otherwise")
    let current = ReplyLogic.requestMessages(history: [], question: makeUser(id: "u3", content: "this", files: [image]),
                                             thinking: false, latestReminder: nil, images: false)
    let sent = String(decoding: try JSONEncoder().encode(current), as: UTF8.self)
    try check(sent.contains("server-1"), "this round's picture is never swapped for a note")
}

@MainActor
func testTextAfterDisplayMathAndDictationAndPasteboard() throws {
    let document = "$$\nE=mc^2\n$$ where E is energy.\n\nMore text.\n\n- $$ moderate\n- $$$ expensive"
    let blocks = MarkdownBlockParser.parse(document)
    guard case let .math(formula, closed) = blocks.first else { throw TestFailure(description: "math first: \(blocks)") }
    try checkEqual(formula, "E=mc^2")
    try check(closed, "closed by the marker even with text after it")
    let rest = String(describing: blocks.dropFirst())
    try check(rest.contains("where E is energy.") && rest.contains("More text."), "text after math survives: \(rest)")
    try check(!String(describing: blocks.last!).contains("math"), "price bands are not formulas: \(blocks.last!)")

    let engine = IncrementalMarkdownEngine()
    var streamed = ""
    var last: [MarkdownBlock] = []
    for character in document {
        streamed.append(character)
        last = engine.parse(streamed, isStreaming: true)
    }
    try checkEqual(last, blocks, "streaming must match the finished parse")
    for prices in ["$$ moderate\n$$$ expensive", "$$ moderate\n\ntext\n\n$$\nx = 1\n$$"] {
        try check(!String(describing: MarkdownBlockParser.parse(prices).first!).contains("math"), "words: \(prices)")
    }

    try checkEqual(ReplyLogic.appendingDictation("this", to: "Please translate"), "Please translate this")
    try checkEqual(ReplyLogic.appendingDictation("这个", to: "请翻译"), "请翻译这个")
    try checkEqual(ReplyLogic.appendingDictation(", please", to: "Now"), "Now, please")
    try checkEqual(ReplyLogic.appendingDictation("b", to: "a "), "a b")

    let safari = ["com.apple.webarchive", "com.apple.flat-rtfd", "public.rtf", "public.utf8-plain-text"]
    try check(!UploadExtensions.holdsFiles(types: safari, hasImages: false, hasText: true), "copied web text is text")
    try check(UploadExtensions.holdsFiles(types: ["com.adobe.pdf"], hasImages: false, hasText: false), "a PDF")
    try check(UploadExtensions.holdsFiles(types: ["com.adobe.pdf"], hasImages: false, hasText: true), "a named PDF")
    try check(UploadExtensions.holdsFiles(types: ["public.zip-archive"], hasImages: false, hasText: false),
              "an unsupported file still reaches the row, which says so")
    try check(UploadExtensions.holdsFiles(types: ["public.file-url"], hasImages: false, hasText: false), "a file URL")
    try check(UploadExtensions.holdsFiles(types: [], hasImages: true, hasText: true), "an image")
}

func testExportKeepsPinsAndConversationSettings() throws {
    var reply = makeAssistant(id: "a1", text: "ok", parentId: "u1")
    reply.model = "model-that-answered"
    var session = Session(id: "keep-1", title: "Kept", createdAt: Date(timeIntervalSince1970: 1_700_000_000),
                          updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
                          messages: [.user(makeUser(id: "u1", content: "q")), .assistant(reply),
                                     // A question after an unanswered one: what an import ending on a question leads to.
                                     .user(makeUser(id: "u2", content: "unanswered", parentId: "a1")),
                                     .user(makeUser(id: "u3", content: "asked again", parentId: "u2"))],
                          rootMessageId: "u1")
    session.messages[1] = .assistant({ var a = reply; a.selectedChildId = "u2"; return a }())
    session.messages[2] = .user({ var u = makeUser(id: "u2", content: "unanswered", parentId: "a1"); u.selectedChildId = "u3"; return u }())
    session.messages[0] = .user({ var u = makeUser(id: "u1", content: "q"); u.selectedChildId = "a1"; return u }())
    session.pinned = true
    session.systemPrompt = "Answer briefly."
    session.model = "chosen-model"
    session.thinking = true
    session.search = false

    let url = try HistoryArchive.exportArchive(sessions: [session], loadFile: { _ in nil }, locale: .enUS)
    defer { try? FileManager.default.removeItem(at: url) }
    let imported = try checkNotNil(try HistoryArchive.importArchive(from: url).sessions.first, "imported")
    try check(imported.pinned, "pin kept")
    try checkEqual(imported.systemPrompt, "Answer briefly.")
    try checkEqual(imported.model, "chosen-model")
    try checkEqual(imported.thinking, true)
    try checkEqual(imported.search, false)
    let models = imported.messages.compactMap { message -> String? in
        if case let .assistant(reply) = message { reply.model } else { nil }
    }
    try checkEqual(models, ["model-that-answered"])
    try checkEqual(Branches.visibleMessages(imported).count, 4)
}

@MainActor
func testUndoLastsAsLongAsItsButton() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("undo-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let repository = SessionRepository(root: base)
    for id in ["one", "two"] {
        try await repository.save(Session(id: id, title: id, createdAt: Date(), updatedAt: Date(),
                                          messages: [.user(makeUser(id: "u-\(id)", content: "hi"))],
                                          rootMessageId: "u-\(id)"))
    }
    let toast = MockToast()
    toast.lifetime = .milliseconds(120)
    let suite = "io.github.wildchiken.vitro.undotests.\(UUID().uuidString)"
    let defaults = try checkNotNil(UserDefaults(suiteName: suite), "defaults suite")
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ChatStore(client: MockDeepSeekClient { _ in AsyncThrowingStream { $0.finish() } },
                          repository: repository,
                          settings: AppSettings(defaults: defaults, keychain: InMemoryKeychainStore()),
                          drafts: MockDrafts(), uploads: MockUploads(), readAloud: MockReadAloud(), toast: toast)
    await store.initialize()

    store.softDelete("one", toast: toast)
    let action = try checkNotNil(toast.lastAction, "an Undo button")
    await store.flushAllForBackground(commitDelete: false)
    let whileInactive = try await repository.loadSession("one")
    try check(whileInactive != nil, "going inactive must not make the delete permanent")
    try check(toast.retracted.isEmpty, "the button is still there")
    try await Task.sleep(for: .milliseconds(500))
    let afterTimeout = try await repository.loadSession("one")
    try check(afterTimeout == nil, "permanent once the button's time is up")
    try checkEqual(toast.retracted, [action.id])

    toast.lifetime = .seconds(60)
    store.softDelete("two", toast: toast)
    await store.flushAllForBackground()
    let afterBackground = try await repository.loadSession("two")
    try check(afterBackground == nil, "backgrounding commits")
    try checkEqual(toast.retracted.count, 2, "and takes the button down")
}

@MainActor
func testVoiceCanUseItsOwnProfile() throws {
    let suite = "io.github.wildchiken.vitro.voicetests.\(UUID().uuidString)"
    let defaults = try checkNotNil(UserDefaults(suiteName: suite), "defaults suite")
    defer { defaults.removePersistentDomain(forName: suite) }
    let keychain = InMemoryKeychainStore()
    let settings = AppSettings(defaults: defaults, keychain: keychain)
    settings.apiKey = "sk-voice"
    keychain.set("sk-chat", account: AppSettings.keychainAccount(for: "other"))
    try checkEqual(settings.voiceAPIConfig.apiKey, "sk-voice", "follows chat by default")
    settings.voiceProfileId = "missing"
    try checkEqual(settings.voiceAPIConfig.apiKey, "sk-voice", "unknown profile falls back")
}
