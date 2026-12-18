import Foundation

extension VoiceTests {
    private static func label(_ text: String, x: Int = 42, y: Int = 60) -> LabelText {
        LabelText(text: text, x: x, y: y)
    }

    static func readerCoordination() throws {
        let dir = scratch.appendingPathComponent("lease")
        let files = FileManager.default
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        func probe() throws -> Int32 {
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = [dir.path, "--probe-lease"]
            try child.run()
            child.waitUntilExit()
            return child.terminationStatus
        }
        try withExtendedLifetime(ReaderLease(directory: dir)) {
            check(try probe() == 2, "second process cannot start a second reader")
        }
        check(try probe() == 0, "pausing releases the lease")
        check(try probe() == 0, "exiting without cleanup cannot block future readers")
        let stored = try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        check(stored.count == 1 && (try? Data(contentsOf: stored[0])) == Data(), "empty lock, no history")
        let other = scratch.appendingPathComponent("link-test")
        try files.createDirectory(at: other, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: other.appendingPathComponent(stored[0].lastPathComponent),
                                     withDestinationURL: stored[0])
        do {
            _ = try ReaderLease(directory: other)
            check(false, "followed symlink")
        } catch ReaderLease.Failure.unavailable { check(true, "refuse symlink") }

        var old = LegacyReaders()
        let running: [Int32: String] = [1: "Voice Local", 2: "Voice Preview"]
        check(old.check([:]) == nil, "no prompt without older apps")
        check(old.check(running, acknowledge: true) == "Voice Local、Voice Preview", "no blind confirmation")
        check(old.check(running) != nil, "menu cannot bypass the warning")
        check(old.check(running, acknowledge: true) == nil && old.check(running) == nil,
              "pause confirmation applies to these processes only")
        check(old.check([1: "Voice Local", 3: "Reader"]) == "Reader", "new legacy app requires a pause")
        check(old.check([:]) == nil && old.check(running) != nil, "discard departed process IDs")
    }

    static func replySequences() {
        let sentence = Trial.sentence
        let full = label(sentence)
        let expected = Reply(text: sentence, key: full.key)
        let first = label("今天的天气真不错。", x: 310, y: 235)
        let rest = "等忙完了，我们一起去河边散散步，好吗？"
        let moved = label("今 天的天气真不错 ！\n" + rest, x: 575, y: 380)
        var t = ReplyTracker()
        t.update([full], window: 1, readInitial: false, at: 0)
        t.update([moved], window: 2, readInitial: true, at: 60)
        check(t.takeReady(at: 61).isEmpty, "baseline stays quiet across long idle, displays and reflow")
        t.update([], window: 1, readInitial: false, at: 62)
        t.remove(window: 2, at: 65)
        t.update([full], window: 3, readInitial: true, at: 69)
        check(t.takeReady(at: 70).isEmpty, "window replaced after a four second gap")
        t.remove(window: 3, at: 72)
        t.update([full, moved, full], window: 4, readInitial: true, at: 81)
        check(t.takeReady(at: 82) == [expected], "a distinct later reply may repeat the same phrase")
        t.update([moved], window: 4, readInitial: true, at: 180)
        check(t.takeReady(at: 181).isEmpty, "still visible after long idle")

        t = ReplyTracker()
        t.update([], window: 1, readInitial: false, at: 0)
        t.update([first], window: 1, readInitial: false, at: 1)
        check(t.takeReady(at: 1.2).isEmpty, "settle before reading an early prefix")
        t.update([moved], window: 1, readInitial: false, at: 1.25)
        t.update([full], window: 2, readInitial: true, at: 1.4)
        t.update([first], window: 2, readInitial: true, at: 1.5)
        check(t.takeReady(at: 2) == [expected], "stream, mirrored overlay and late prefix coalesce")
        t.update([full], window: 1, readInitial: true, at: 2.1)
        t.update([full], window: 2, readInitial: true, at: 2.5)
        check(t.takeReady(at: 4).isEmpty, "no second output for the complete reply")

        t = ReplyTracker()
        t.update([first], window: 1, readInitial: true, at: 0)
        t.changing(window: 1)
        check(t.takeReady(at: 1).isEmpty, "do not read an old prefix while OCR is in progress")
        t.update([first], window: 1, readInitial: true, newerFrame: true, at: 1.1)
        check(t.takeReady(at: 1.5).isEmpty, "stale OCR callback keeps the hold")
        t.update([full], window: 1, readInitial: true, at: 1.7)
        check(t.takeReady(at: 2.2) == [expected], "slow OCR delivers one full sentence")
        t = ReplyTracker()
        t.update([first], window: 1, readInitial: true, newerFrame: true, at: 0)
        check(t.takeReady(at: 2.9).map(\.text) == [first.text], "a busy stream cannot starve speech")
        t.update([full], window: 1, readInitial: true, at: 3.2)
        check(t.takeReady(at: 4).map(\.text) == [rest], "bounded wait does not repeat the prefix")

        t = ReplyTracker()
        t.update([first], window: 1, readInitial: true, at: 1)
        check(t.takeReady(at: 1.6).map(\.text) == [first.text], "stable prefix is read")
        t.update([], window: 1, readInitial: true, at: 2)
        t.update([moved], window: 1, readInitial: true, at: 2.25)
        check(t.takeReady(at: 3).map(\.text) == [rest], "only the unspoken suffix after blank and reflow")
        t.update([label("今天的天气真不错。等忙完了，")], window: 1, readInitial: true, at: 4)
        t.update([full], window: 1, readInitial: true, at: 5)
        check(t.takeReady(at: 6).isEmpty, "shrinking OCR never resets the high-water mark")

        t = ReplyTracker()
        t.update([label("Ｅｎｇ")], window: 1, readInitial: true, at: 1)
        t.update([label("English")], window: 1, readInitial: true, at: 1.6)
        check(t.takeReady(at: 2.6).map(\.text) == ["English"], "wait for complete English word")
        t.update([label("ENGLISH, speaking!")], window: 1, readInitial: true, at: 3)
        check(t.takeReady(at: 4).map(\.text) == ["speaking!"], "preserve original case on new words")
        t.update([label("好"), label("好的"), label("今天练习 English speaking。")],
                 window: 1, readInitial: true, at: 5)
        check(t.takeReady(at: 6).map(\.text) == ["好", "好的", "今天练习 English speaking。"],
              "keep separate coexisting labels and preserve their order")
        t.update([label("100%"), label("100"), label("1+2"), label("1-2")],
                 window: 1, readInitial: true, at: 7)
        check(t.takeReady(at: 8).count == 4, "do not discard operators or percentages")

        t = ReplyTracker()
        var text = ""
        for i in 0..<sentence.count {
            let time = Double(i) / 4
            t.update([label(String(sentence.prefix(i + 1)))], window: 1, readInitial: true, at: time)
            text += t.takeReady(at: time).map(\.text).joined()
        }
        text += t.takeReady(at: 12).map(\.text).joined()
        check(LabelText.key(for: text) == full.key, "long stream speaks each character once")
        verifySplits()
        revisedReplies()
    }

    private static func revisedReplies() {
        let a = "春天的风很轻。", b = "Good morning."
        let c = "我们一起散步吧。", d = "现在出发吧。"
        let original = [a, b, c], changed = [a, b, d]
        let whole = original.joined(separator: "\n")
        let edited = changed.joined(separator: "\n")
        func rows(_ texts: [String]) -> [LabelText] {
            texts.enumerated().map { label($0.element, y: 60 + 42 * $0.offset) }
        }
        func replay(_ initial: [String], _ next: [String], interval: Double, blank: Bool = false,
                    mirror: Bool = false, baseline: Bool = false) -> [String] {
            var t = ReplyTracker()
            t.update(rows(initial), window: 1, readInitial: !baseline, at: 0)
            var result = t.takeReady(at: interval)
            if blank { t.update([], window: 1, readInitial: true, at: interval) }
            let window: UInt32 = mirror ? 2 : 1
            t.update(rows(next), window: window, readInitial: true, at: interval + 0.05)
            result += t.takeReady(at: interval + 1.1)
            t.update(rows(next), window: window, readInitial: true, at: interval + 1.2)
            result += t.takeReady(at: interval + 2.2)
            return result.map(\.text)
        }
        for before in [[whole], original, [a + b, c], [a, b + c]] {
            for after in [[edited], changed, [a + b, d], [a, b + d]] {
                for blank in [false, true] {
                    for mirror in [false, true] {
                        for interval in [0.15, 1.3, 11.0] {
                            let got = replay(before, after, interval: interval, blank: blank, mirror: mirror)
                            let expected = interval < 0.4 ? edited : whole + d
                            check(LabelText.key(for: got.joined()) == LabelText.key(for: expected),
                                  "last row revision \(before) -> \(after) \(interval), blank=\(blank), mirror=\(mirror) \(got)")
                        }
                    }
                }
            }
        }
        check(replay([whole], [edited], interval: 1, baseline: true) == [d],
              "a revision of the initial screen does not read the old text")
        check(replay([whole], [whole, edited], interval: 1) == [whole, edited],
              "coexisting bubbles with the same opening are separate replies")
        check(replay(["好的。一起散步吧。"], ["好的。现在出发吧。"], interval: 1)
              == ["好的。一起散步吧。", "好的。现在出发吧。"],
              "a short greeting is not sufficient to suppress an opening")
        check(replay(["The weather is nice. Walk east."], ["The weather is nice. Walk west."],
                     interval: 1).last == "Walk west.", "do not cut inside an English phrase")
        check(replay(["第一步先准备\n上一次计划"], ["第一步先准备\n改过的计划"], interval: 1).last == "改过的计划",
              "line breaks without punctuation survive OCR")
        var t = ReplyTracker()
        t.update(rows([whole]), window: 1, readInitial: true, at: 0)
        _ = t.takeReady(at: 1)
        t.update(rows([edited]), window: 1, readInitial: true, at: 2)
        t.update(rows([whole]), window: 1, readInitial: true, at: 2.1)
        check(t.takeReady(at: 4).isEmpty, "discard an unspoken update reverted to the committed bubble")
        t.update(rows([edited]), window: 1, readInitial: true, at: 5)
        t.update(rows([edited + "带上水。"]), window: 1, readInitial: true, at: 5.1)
        check(t.takeReady(at: 6).map(\.text) == [d + "带上水。"], "resumed revision still knows the spoken head")
        let extra = "出门记得带钥匙。"
        check(replay([whole, extra], [edited, extra], interval: 1) == [whole, extra, d],
              "unchanged neighboring reply is not spoken again")
        check(replay([whole, extra], [edited, extra], interval: 0.1) == [edited, extra],
              "replace a pending paragraph in place ahead of its neighbor")
        for clipped in [[c], [b, c], [a], [a, b]] {
            for interval in [0.1, 1.5] {
                t = ReplyTracker()
                var received = [Reply]()
                for (i, frame) in [[whole], clipped, changed, [edited]].enumerated() {
                    let now = Double(i) * interval
                    received += t.takeReady(at: now)
                    t.update(rows(frame), window: 1, readInitial: true, at: now)
                }
                received += t.takeReady(at: 10)
                let expected = interval < 0.4 ? edited : whole + d
                check(LabelText.key(for: received.map(\.text).joined()) == LabelText.key(for: expected),
                      "clipped layout before revision \(clipped), \(interval)")
            }
        }
    }

    // Count words across the whole sequence. Merely seeing a single callback
    // would miss a repeated prefix inside an utterance or a dropped suffix.
    private static func verifySplits() {
        let full = label(Trial.sentence)
        typealias Frame = (at: Double, window: UInt32, rows: [String])
        for i in 1..<full.text.count {
            let start = String(full.text.prefix(i))
            let end = String(full.text.dropFirst(i))
            guard !label(end).key.isEmpty else { continue }
            let early: Frame = (0, 1, [start])
            let whole: Frame = (0, 1, [full.text])
            let update: Frame = (0.3, 1, [full.text])
            let mirror: Frame = (0.3, 2, [full.text])
            let split: Frame = (0, 1, [start, end])
            var sequences: [[Frame]] = [
                [early, update], [early, mirror], [whole, (0.3, 2, [start])],
                [early, (0.2, 1, []), (0.35, 1, [full.text])],
                [whole, (1.8, 1, [start, end])], [split, (1.8, 1, [full.text])],
                [early, update, (0.7, 1, [start]), (1.8, 2, [full.text])],
                [early, (1.3, 2, [full.text]), (1.4, 1, [start]), (1.9, 1, [full.text])],
                [early, (0.25, 1, [start, full.text]), (1.4, 1, [full.text])],
            ]
            if label(end).key.count >= 3 { sequences.append([whole, (1.8, 1, [end])]) }
            for (variant, sequence) in sequences.enumerated() {
                var tracker = ReplyTracker()
                var spoken = ""
                for (index, frame) in sequence.enumerated() {
                    spoken += tracker.takeReady(at: frame.at).map(\.text).joined()
                    let labels = frame.rows.enumerated().map { row in
                        label(row.element, x: 100 + 70 * index, y: 50 * index + 100 * row.offset)
                    }
                    tracker.update(labels, window: frame.window, readInitial: true, at: frame.at)
                }
                spoken += tracker.takeReady(at: 8).map(\.text).joined()
                check(LabelText.key(for: spoken) == full.key, "split \(i), animation \(variant)")
            }
        }
    }

    static func automaticSpeech() async throws {
        let full = label(Trial.sentence)
        let reply = Reply(text: full.text, key: full.key)
        let fake = FakeEngine()
        let out = FakeOutput()
        let speaker = Speaker(output: out, engine: fake)
        fake.holdPreload = true
        fake.holdRender = true
        out.hold = true
        var received = [Reply]()
        let buffer = ReplyBuffer { replies in
            received += replies
            speaker.readReplies(replies)
        }
        speaker.setSerena(true)
        buffer.update([], window: 1, readInitial: false)
        buffer.update([label("今天的天气真不错。")], window: 1, readInitial: false)
        buffer.update([full], window: 2, readInitial: true)
        buffer.remove(window: 1)
        try await eventually { received.count == 1 && fake.pending.count == 1 }
        check(received == [reply] && out.events.isEmpty, "static last frame waits silently during warmup")
        speaker.readReplies([reply, reply])
        fake.pending.removeFirst().resume()
        try await eventually { fake.rendering != nil }
        speaker.readReplies([reply])
        fake.rendering?.resume()
        fake.rendering = nil
        try await eventually { out.pending != nil }
        speaker.readReplies([reply])
        let firstCompletion = out.pending
        firstCompletion?(true)
        firstCompletion?(false)
        try await Task.sleep(for: .milliseconds(50))
        check(fake.texts == [Trial.sentence] && out.events == ["wav"] && out.acceptedWAVs == 1,
              "no duplicate while warming, rendering, playing or completing")
        check(speaker.useSerena, "a stale error cannot turn Serena off")
        out.hold = false
        fake.holdRender = false
        fake.holdPreload = false
        speaker.read([Trial.sentence])
        try await eventually { out.acceptedWAVs == 2 }
        check(fake.texts.count == 2, "explicit preview remains repeatable")
        buffer.update([label("Next")], window: 1, readInitial: true)
        buffer.clear(reset: true)
        buffer.update([full], window: 1, readInitial: false)
        try await Task.sleep(for: .seconds(1))
        check(received == [reply] && out.events == ["wav", "wav"], "pause cancels delayed replies")
        speaker.stop()

        for failure in [VoiceFailure.timeout, .audio, .playback] {
            let engine = FakeEngine()
            let device = FakeOutput()
            let voice = Speaker(output: device, engine: engine)
            if failure == .playback { device.playback = nil } else { engine.failure = failure }
            var failures = [VoiceFailure]()
            voice.failure = { failures.append($0) }
            voice.setSerena(true)
            voice.readReplies([reply, reply])
            voice.read(["Next"])
            try await eventually { voice.modelState == .failed }
            check(device.systemParts.isEmpty && voice.useSerena, "no automatic speaker substitution")
            voice.useSystemForWaiting()
            try await eventually { device.events.last == "Next" }
            check(failures == [failure] && device.acceptedWAVs == 0 &&
                  device.events.filter { $0 != "wav" } == [Trial.sentence, "Next"],
                  "one audible system fallback only, queue preserved")
            voice.stop()
        }

        let late = FakeOutput()
        let engine = FakeEngine()
        let voice = Speaker(output: late, engine: engine)
        var errors = 0
        voice.interruptedPlayback = { errors += 1 }
        late.hold = true
        voice.setSerena(true)
        voice.readReplies([reply, reply])
        voice.read(["下一句。"])
        try await eventually { late.pending != nil }
        let callback = late.pending
        late.hold = false
        callback?(false)
        callback?(false)
        try await eventually { late.acceptedWAVs == 2 }
        check(errors == 1 && late.events == ["wav", "wav"] && voice.useSerena &&
              engine.texts == [Trial.sentence, "下一句。"], "interruption skips replay and keeps Serena")
        voice.stop()
    }
}
