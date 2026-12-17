import Foundation

func testReadAlong() throws {
    // Sentences: Markdown link targets dropped, empty pieces skipped.
    let sentences = ReadAlong.sentences("Hello **world**. 你好。\n- See [the guide](https://example.com/a) today")
    try checkEqual(sentences.map { ReadAlong.key($0) }, ["helloworld", "你好", "seetheguidetoday"])

    // Rendered text matches spoken Markdown by letters and digits.
    try check(ReadAlong.matches(shown: ReadAlong.key("Hello world."), spoken: ReadAlong.key("Hello **world**.")),
              "Markdown marks must not stop a match")
    try check(!ReadAlong.matches(shown: "ok", spoken: "okay"), "Short keys need an exact match")

    // Timeline: a voice 20% slower than the estimate, with pauses at sentence ends.
    let text = "The first sentence is here. 第二句话稍微长一点。The last one."
    let timeline = ReadAlongTimeline(text: text)
    try checkEqual(timeline.sentences.count, 3)
    var ends: [Double] = []
    var clock = 0.0
    for sentence in timeline.sentences {
        clock += ReadAlong.estimatedSeconds(sentence) * 1.2
        ends.append(clock + 0.175)
        clock += 0.35
    }
    try checkEqual(timeline.sentence(at: 0.1, pauses: ends), 0)
    try checkEqual(timeline.sentence(at: ends[0] - 0.05, pauses: ends), 0, "Still the first sentence just before its pause")
    try checkEqual(timeline.sentence(at: ends[0] + 0.05, pauses: ends), 1, "Snaps to the pause, not the estimate")
    try checkEqual(timeline.sentence(at: ends[1] + 0.05, pauses: ends), 2)
    try checkEqual(timeline.sentence(at: -1, pauses: ends), nil)

    // A comma's short pause past halfway is not the sentence end; the longer pause near the estimate is.
    let commaText = "这是第一句话，中间有一个逗号停顿。第二句。"
    let commaTimeline = ReadAlongTimeline(text: commaText)
    let first = ReadAlong.estimatedSeconds(commaTimeline.sentences[0])
    let comma = ReadAlongPause(at: first * 0.6, length: 0.2)
    let end = ReadAlongPause(at: first * 1.05, length: 0.5)
    try checkEqual(commaTimeline.sentence(at: first * 0.8, pauses: [comma, end]), 0, "A comma does not end the sentence")
    try checkEqual(commaTimeline.sentence(at: first * 1.1, pauses: [comma, end]), 1)

    // Pauses: silence before the first sound is not a pause; a gap between sounds is.
    var detector = PauseDetector(sampleRate: 1000)
    let tone = (0..<300).map { Float(sin(Double($0) * 0.9)) * 0.2 }
    let silence = [Float](repeating: 0, count: 300)
    detector.append(silence + tone + silence + tone)
    try checkEqual(detector.pauses.count, 1)
    try check(abs(detector.pauses[0] - 0.75) < 0.03, "Pause middle near 0.75 s, got \(detector.pauses[0])")
    try check(abs(detector.found[0].length - 0.3) < 0.03, "Pause length near 0.3 s, got \(detector.found[0].length)")
}

func testTitleWriter() throws {
    try checkEqual(TitleWriter.cleaned("标题：「Swift 并发入门」。\n解释"), "Swift 并发入门")
    try checkEqual(TitleWriter.cleaned("**Title: \"Packing for Iceland\"**"), "Packing for Iceland")
    try checkEqual(TitleWriter.cleaned("\n\n  “周末徒步路线” \n"), "周末徒步路线")
    try checkEqual(TitleWriter.cleaned("  。 "), nil)
    try check(TitleWriter.prompt(question: String(repeating: "a", count: 5000), reply: "b").count < 2600,
              "Long questions are cut")
}

func testBranchSwitchDirection() throws {
    let versions = [
        "a1": MessageVersions(ids: ["a1", "a2", "a3"], index: 0),
        "a2": MessageVersions(ids: ["a1", "a2", "a3"], index: 1),
        "a3": MessageVersions(ids: ["a1", "a2", "a3"], index: 2),
    ]
    try checkEqual(Branches.switchDirection(from: ["u", "a1", "u2"], to: ["u", "a2"], versions: versions), 1)
    try checkEqual(Branches.switchDirection(from: ["u", "a3"], to: ["u", "a1", "x"], versions: versions), -1)
    try checkEqual(Branches.switchDirection(from: ["u", "a1"], to: ["u", "a1", "u2"], versions: versions), nil,
                   "A new message is not a switch")
    try checkEqual(Branches.switchDirection(from: [], to: ["u"], versions: versions), nil)
    try checkEqual(Branches.switchDirection(from: ["u", "b"], to: ["u", "a1"], versions: versions), nil,
                   "Only siblings count")
}

func testCodeLines() throws {
    let lines = MarkdownHighlighter.lines(of: AttributedString("let a = 1\n\nlet b = 2\n"))
    try checkEqual(lines.map { String($0.characters) }, ["let a = 1", "", "let b = 2", ""])
    try checkEqual(MarkdownHighlighter.lines(of: AttributedString("")).count, 1)
}
