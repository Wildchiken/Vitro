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

    // Pauses: silence before the first sound is not a pause; a gap between sounds is.
    var detector = PauseDetector(sampleRate: 1000)
    let tone = (0..<300).map { Float(sin(Double($0) * 0.9)) * 0.2 }
    let silence = [Float](repeating: 0, count: 300)
    detector.append(silence + tone + silence + tone)
    try checkEqual(detector.pauses.count, 1)
    try check(abs(detector.pauses[0] - 0.75) < 0.03, "Pause middle near 0.75 s, got \(detector.pauses[0])")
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
