import Foundation

extension VoiceTests {
    private static func automatic(_ text: String) -> Reply {
        Reply(text: text, key: LabelText.key(for: text))
    }

    private static func longPassages() {
        func split(_ text: String) -> [String] {
            QwenVoice.segments(text)
        }
        let left = String(repeating: "今天", count: 27)
        let right = String(repeating: "散步", count: 28)
        for mark in ["。", "！", "？", "，", "；", "\n", "、"] {
            let sample = left + mark + right
            check(split(sample) == [left + mark, right], "prefer natural boundary \(mark)")
        }
        let sentence = left + "。" + "早上好，" + right
        check(split(sentence) == [left + "。", "早上好，" + right], "prefer sentence over comma")
        for n in [1, 95, 96, 97, 155, 191, 192, 193, 601] {
            let sample = String(repeating: "春", count: n)
            let clips = split(sample)
            check(clips.count == (n + 95) / 96 && clips.joined() == sample &&
                  clips.allSatisfy(QwenVoice.accepts), "bounded, lossless hard cuts at \(n)")
        }
        // An extended grapheme can span multiple scalars. No split in the
        // middle of a variation sequence and no lost or duplicated punctuation.
        let multi = String(repeating: "晴\u{FE0F}天", count: 51)
        let chunks = split(multi)
        check(chunks.count == 2 && chunks.joined() == multi &&
              chunks.allSatisfy { $0.unicodeScalars.count <= 96 && $0.first != "\u{FE0F}" },
              "count scalars but preserve graphemes")
        for token in ["<|", "|>", "\u{0}"] {
            let unsafe = left + token + right
            check(split(unsafe).isEmpty && !QwenVoice.accepts(unsafe), "never cut through a blocked token")
        }
    }

    static func mixedReplies() async throws {
        longPassages()
        let samples = [Trial.bilingual, Fixture.mixed, Fixture.inline, Fixture.reverse, Fixture.englishOnly,
                       Trial.sentence, "3.14 是近似值。Skydive Voice 开始朗读。OK，再见。", "ＡＢＣ，准备好了！"]
        let output = FakeOutput()
        let engine = FakeEngine()
        let speaker = Speaker(output: output, engine: engine)
        output.hold = true
        engine.holdPreload = true
        speaker.setSerena(true)
        let first = automatic(samples[0])
        speaker.readReplies([first, first])
        try await eventually { engine.pending.count == 1 }
        speaker.readReplies([first])
        check(output.events.isEmpty && engine.texts.isEmpty, "one model waits silently during warmup")
        engine.pending.removeFirst().resume()
        try await eventually { output.pending != nil }
        speaker.readReplies([first])
        let done = output.pending
        output.hold = false
        done?(true)
        done?(false)
        for (i, text) in samples.enumerated().dropFirst() {
            let item = automatic(text)
            speaker.readReplies([item, item])
            try await eventually { output.acceptedWAVs == i + 1 }
        }
        check(engine.texts == samples && output.systemParts.isEmpty && engine.preloads == 1,
              "one verbatim model request per complete English, Mandarin or mixed reply")

        // Only length can force multiple clips, never a change of language.
        for paragraph in [String(repeating: Trial.sentence, count: 9),
                          String(repeating: "今天的风很轻，good morning。", count: 13),
                          String(repeating: "Good morning, everyone! ", count: 10)] {
            let parts = QwenVoice.segments(paragraph)
            let previous = output.acceptedWAVs
            speaker.readReplies([automatic(paragraph), automatic(paragraph)])
            try await eventually { output.acceptedWAVs == previous + parts.count }
            check(parts.count > 1 && engine.texts.suffix(parts.count).joined() == paragraph &&
                  parts.allSatisfy(QwenVoice.accepts) && output.systemParts.isEmpty,
                  "intentional repetitions survive long replies without any system voice")
        }
        speaker.stop()
        try await mixedRetry()
        try await mixedPressure()
    }

    private static func mixedRetry() async throws {
        for issue in [VoiceFailure.timeout, .playback, .model] {
            let reply = automatic(Trial.bilingual)
            let out = FakeOutput(), engine = FakeEngine()
            let speaker = Speaker(output: out, engine: engine)
            var failures = [VoiceFailure]()
            speaker.failure = { failures.append($0) }
            engine.failure = issue == .timeout ? issue : nil
            engine.holdPreload = issue == .model
            if issue == .playback { out.playback = nil }
            speaker.setSerena(true)
            speaker.readReplies([reply, reply])
            if issue == .model {
                try await eventually { engine.pending.count == 1 }
                engine.pending.removeFirst().resume(throwing: issue)
            }
            try await eventually { speaker.modelState == .failed }
            speaker.readReplies([reply])
            check(failures == [issue] && speaker.useSerena && out.systemParts.isEmpty && out.acceptedWAVs == 0,
                  "nothing voiced automatically after \(issue)")
            engine.failure = nil
            out.playback = true
            speaker.retrySerena()
            speaker.retrySerena()
            try await eventually { out.acceptedWAVs == 1 }
            check(engine.texts == Array(repeating: Trial.bilingual, count: issue == .timeout ? 2 : 1) &&
                  out.systemParts.isEmpty && speaker.useSerena, "retry once, reuse a rejected WAV on \(issue)")
            speaker.stop()
        }
    }

    private static func mixedPressure() async throws {
        let out = FakeOutput(), engine = FakeEngine()
        let speaker = Speaker(output: out, engine: engine)
        var status: Speaking?
        speaker.changed = { status = $0 }
        speaker.setSerena(true)
        try await eventually { speaker.modelState == .ready }
        speaker.memoryPressureChanged(true)
        for text in [Fixture.englishOnly, Trial.bilingual, "最后一句。"] {
            speaker.readReplies([automatic(text), automatic(text)])
        }
        check(out.events.isEmpty && status == .waiting && engine.texts.isEmpty && speaker.useSerena,
              "memory warning holds all languages without requesting a different voice")
        speaker.memoryPressureChanged(false)
        try await eventually { out.acceptedWAVs == 3 }
        check(engine.texts == [Fixture.englishOnly, Trial.bilingual, "最后一句。"] && out.systemParts.isEmpty,
              "resume the exact queue once with Serena")
        speaker.stop()
    }

    static func mixedReflow() {
        let a = Fixture.start, b = Fixture.english, c = Fixture.end
        let reference = LabelText.key(for: Fixture.mixed)
        let sequences: [[[String]]] = [
            [[a], [a + b], [Fixture.mixed], [Fixture.mixed]],
            [[a, b], [], [Fixture.mixed]],
            [[a, b], [Fixture.mixed]],
            [[a, b, c], [], [Fixture.mixed]],
            [[a + b], [a, b + c], [Fixture.mixed]],
            [[Fixture.mixed], [a, b, c], [], [Fixture.mixed]],
            [[a], [a, b], [a, b, c], [Fixture.mixed]],
        ]
        for (index, frames) in sequences.enumerated() {
            for interval in [0.1, 1.2] {
                let spoken = replay(frames, interval: interval, mirror: false).joined()
                check(LabelText.key(for: spoken) == reference,
                      "mixed reflow \(index) at \(interval) seconds: \(spoken)")
            }
        }
        let fixtures = [[a, b, "等忙完了，", "我们一起去河边散散步，好吗？"], ["好", "OK", "走", "吧"]]
        for parts in fixtures {
            let prior = Array(parts.prefix(2))
            check(replay([prior, parts], interval: 1.3, mirror: false) == parts,
                  "independent additions to a stable stack stay separate")
            let expected = LabelText.key(for: parts.joined())
            let full = layouts(parts)
            // Exhaust every wrap of each prefix followed by two layouts of
            // the complete reply. Check spoken content, not callback counts.
            let prefixes = (1...parts.count).flatMap { layouts(Array(parts.prefix($0))) }
            for first in prefixes {
                for second in full {
                    for third in full {
                        checkLayouts([first, second, third], expected: expected)
                        checkLayouts([first, [], second, third], expected: expected)
                    }
                }
            }
        }
        var tracker = ReplyTracker()
        tracker.update([LabelText(text: "好", x: 10, y: 10)], window: 1, readInitial: true, at: 0)
        _ = tracker.takeReady(at: 1)
        tracker.remove(window: 1, at: 1.1)
        tracker.update([LabelText(text: "好天气。", x: 120, y: 320)], window: 1, readInitial: true, at: 1.2)
        check(tracker.takeReady(at: 2).map(\.text) == ["好天气。"], "unrelated short prefix at another location")
    }

    private static func checkLayouts(_ frames: [[String]], expected: String) {
        for interval in [0.15, 1.3] {
            for mirror in [false, true] {
                let result = replay(frames, interval: interval, mirror: mirror)
                check(LabelText.key(for: result.joined()) == expected,
                      "reflow \(frames) at \(interval), mirror=\(mirror): \(result)")
            }
        }
    }

    private static func layouts(_ parts: [String]) -> [[String]] {
        (0..<(1 << (parts.count - 1))).map { mask in
            var rows = [parts[0]]
            for i in 1..<parts.count {
                if mask & (1 << (i - 1)) == 0 { rows[rows.count - 1] += parts[i] }
                else { rows.append(parts[i]) }
            }
            return rows
        }
    }

    private static func replay(_ frames: [[String]], interval: Double, mirror: Bool) -> [String] {
        var tracker = ReplyTracker()
        var spoken = [String]()
        for (i, rows) in frames.enumerated() {
            let time = Double(i) * interval
            spoken += tracker.takeReady(at: time).map(\.text)
            let labels = rows.enumerated().map {
                LabelText(text: $0.element, x: 50, y: 45 + 50 * $0.offset)
            }
            tracker.update(labels, window: mirror ? UInt32(1 + i % 2) : 1, readInitial: true, at: time)
        }
        return spoken + tracker.takeReady(at: 20).map(\.text)
    }
}
