import Foundation

extension VoiceTests {
    private static func automaticReply(_ text: String) -> Reply {
        Reply(text: text, key: LabelText.key(for: text))
    }

    static func continuousSpeech() async throws {
        try await together()
        try await prefetched()
        try await interrupted()
        try await invalidInput()
        try await retryAfterEdit()
        try await growingSentence()
        try await retryUnderPressure()
        for phase in DraftPhase.allCases {
            for separated in [true, false] {
                try await editedDuringSpeech(phase, split: separated)
            }
        }
    }

    private static func growingSentence() async throws {
        // Simulate the user's comma followed by an English tail arriving
        // either during synthesis or after the first samples reached output.
        for inFlight in [true, false] {
            let engine = FakeEngine(), device = FakeOutput()
            let speaker = Speaker(output: device, engine: engine)
            var tracker = ReplyTracker()
            func show(_ text: String, at now: Double) {
                let label = LabelText(text: text, x: 60, y: 100)
                tracker.update([label], window: 1, readInitial: true, at: now)
                speaker.readReplies(tracker.takeReady(at: now + 1))
            }
            let start = "今天的风很轻，"
            speaker.setSerena(true)
            engine.holdRender = inFlight
            show(start, at: 0)
            if inFlight { try await eventually { engine.rendering != nil } }
            else { try await eventually { device.acceptedWAVs == 1 } }
            show(Trial.bilingual, at: 2)
            show(Trial.bilingual, at: 4)
            engine.holdRender = false
            engine.rendering?.resume()
            engine.rendering = nil
            try await eventually { device.acceptedWAVs == (inFlight ? 1 : 2) }
            check(engine.texts == [start, inFlight ? Trial.bilingual : "good morning。"] &&
                  device.systemParts.isEmpty, "English continuation never switches voice or replays audible Mandarin")
            speaker.stop()
        }
    }

    private static func retryUnderPressure() async throws {
        let engine = FakeEngine(), device = FakeOutput()
        let speaker = Speaker(output: device, engine: engine)
        speaker.setSerena(true)
        engine.failure = .timeout
        speaker.readReplies([automaticReply(Trial.bilingual)])
        try await eventually { speaker.modelState == .failed }
        engine.failure = nil
        speaker.memoryPressureChanged(true)
        speaker.retrySerena()
        check(speaker.modelState == .constrained && device.events.isEmpty,
              "retry under pressure waits and retains the selected voice")
        speaker.memoryPressureChanged(false)
        try await eventually { device.acceptedWAVs == 1 }
        check(engine.texts == [Trial.bilingual, Trial.bilingual] && device.systemParts.isEmpty,
              "only one audible start after transient timeout and pressure")
        speaker.stop()
    }

    private static func together() async throws {
        let engine = FakeEngine(), device = FakeOutput()
        let speaker = Speaker(output: device, engine: engine)
        var states = [Speaking]()
        speaker.changed = { if let value = $0 { states.append(value) } }
        device.hold = true
        engine.holdRender = true
        speaker.speed = 1.2
        speaker.setSerena(true)
        let rows = [Fixture.start, Fixture.english, Fixture.end].map(automaticReply)
        speaker.readReplies(rows + rows)
        try await eventually { engine.rendering != nil }
        check(device.events.isEmpty && states.last == .requesting, "buffering never claims playback")
        speaker.readReplies(rows)
        engine.rendering?.resume()
        engine.rendering = nil
        try await eventually { device.pending != nil }
        speaker.readReplies(rows)
        check(engine.texts == [Fixture.mixed] && device.events == ["wav"] &&
              device.rates == [1.2] && states.filter({ $0 == .serena }).count == 1,
              "multiple recognized rows go to one speaker in one inference with one speed adjustment")
        let ended = device.pending
        ended?(true)
        ended?(false)
        device.hold = false
        engine.holdRender = false
        speaker.readReplies([automaticReply(Trial.bilingual)])
        try await eventually { device.acceptedWAVs == 2 }
        check(engine.texts == [Fixture.mixed, Trial.bilingual] && device.systemParts.isEmpty,
              "no English renderer on any Serena path")
        speaker.setSerena(false)
        speaker.readReplies([automaticReply(Fixture.mixed), automaticReply(Fixture.mixed)])
        check(device.systemParts.map(\.text) == [Fixture.start, Fixture.english, Fixture.end] &&
              device.acceptedWAVs == 2, "default macOS path remains available by choice")
        speaker.stop()
    }

    private static func prefetched() async throws {
        let engine = FakeEngine(), device = FakeOutput()
        let speaker = Speaker(output: device, engine: engine)
        device.hold = true
        speaker.setSerena(true)
        let long = String(repeating: "今天的风很轻，good morning。", count: 14)
        let parts = QwenVoice.segments(long)
        check(parts.count >= 3, "multi-part input")
        let reply = automaticReply(long)
        speaker.readReplies([reply, reply])
        try await eventually { engine.texts.count == 2 && device.acceptedWAVs == 1 }
        check(engine.texts == Array(parts.prefix(2)), "only the next model segment is prepared in advance")
        speaker.readReplies([reply])
        let stale = device.pending
        stale?(true)
        stale?(false)
        try await eventually { device.acceptedWAVs == 2 }
        device.hold = false
        device.pending?(true)
        try await eventually { device.acceptedWAVs == parts.count }
        check(engine.texts == parts && engine.texts.joined() == long && device.systemParts.isEmpty,
              "lookahead and stale callbacks preserve every word without switching voices")
        speaker.stop()
    }

    private static func interrupted() async throws {
        let engine = FakeEngine(), device = FakeOutput()
        let speaker = Speaker(output: device, engine: engine)
        var interruptions = 0
        speaker.interruptedPlayback = { interruptions += 1 }
        speaker.setSerena(true)
        device.hold = true
        let first = automaticReply(Trial.bilingual)
        speaker.readReplies([first])
        try await eventually { device.acceptedWAVs == 1 }
        engine.failure = .timeout
        speaker.readReplies([automaticReply(Fixture.reverse)])
        try await eventually { speaker.modelState == .failed }
        // The first message has started. Never return it to the queue even
        // if the next synthesis fails and the first playback is interrupted.
        let old = device.pending
        speaker.readReplies([first])
        old?(false)
        old?(true)
        check(interruptions == 1 && device.acceptedWAVs == 1 && device.systemParts.isEmpty,
              "no fallback or replay on a late error")
        speaker.useSystemForWaiting()
        check(device.systemParts == Passage.split(Fixture.reverse), "manual fallback only for the unstarted reply")
        speaker.stop()
    }

    private static func invalidInput() async throws {
        let engine = FakeEngine(), device = FakeOutput()
        let speaker = Speaker(output: device, engine: engine)
        var errors = [VoiceFailure]()
        speaker.failure = { errors.append($0) }
        speaker.setSerena(true)
        let bad = String(repeating: "好", count: 95) + "<|im_start|>English"
        let oversized = "a" + String(repeating: "\u{0300}", count: 97)
        speaker.read([bad, "A\u{0000}中文", oversized, Trial.bilingual])
        try await eventually { device.acceptedWAVs == 1 }
        check(engine.texts == [Trial.bilingual] && errors == [.input, .input, .input] &&
              device.systemParts.isEmpty, "unsafe tokens, controls and oversize graphemes cannot change voices")
        speaker.stop()
    }

    private static func retryAfterEdit() async throws {
        let engine = FakeEngine(), device = FakeOutput()
        let speaker = Speaker(output: device, engine: engine)
        let old = automaticReply(Fixture.mixed)
        let change = Fixture.start + " " + Fixture.english + " 我们现在出发吧。"
        let update = Reply(text: "我们现在出发吧。", key: LabelText.key(for: change),
                           edit: Reply.Edit(previousKeys: [old.key], fullText: change))
        device.playback = nil
        speaker.setSerena(true)
        speaker.readReplies([old])
        try await eventually { speaker.modelState == .failed }
        speaker.readReplies([update])
        device.playback = true
        speaker.retrySerena()
        try await eventually { device.acceptedWAVs == 1 }
        check(engine.texts == [old.text, change] && device.systemParts.isEmpty,
              "do not retry stale prepared audio after a silent draft was edited")
        speaker.stop()
    }

    private enum DraftPhase: CaseIterable { case warming, rendering, playing, finished }

    private static func editedDuringSpeech(_ phase: DraftPhase, split: Bool) async throws {
        let engine = FakeEngine(), device = FakeOutput()
        let speaker = Speaker(output: device, engine: engine)
        let opening = [Fixture.start, Fixture.english]
        let last = "我们现在出发吧。"
        let old = opening + [Fixture.end]
        let new = opening + [last]
        var tracker = ReplyTracker()
        func frame(_ lines: [String], at now: Double) {
            let labels = lines.enumerated().map { LabelText(text: $0.element, x: 42, y: 60 + $0.offset * 40) }
            tracker.update(labels, window: 1, readInitial: true, at: now)
            speaker.readReplies(tracker.takeReady(at: now + 1))
        }
        engine.holdPreload = phase == .warming
        engine.holdRender = phase == .rendering
        device.hold = phase == .playing
        speaker.setSerena(true)
        frame(split ? old : [old.joined(separator: "\n")], at: 0)
        switch phase {
        case .warming: try await eventually { engine.pending.count == 1 }
        case .rendering: try await eventually { engine.rendering != nil }
        case .playing, .finished: try await eventually { device.acceptedWAVs == 1 }
        }
        frame(split ? [new.joined(separator: "\n")] : new, at: 2)
        frame([new.joined(separator: "\n")], at: 4)
        if phase == .warming { engine.pending.removeFirst().resume() }
        engine.holdRender = false
        engine.rendering?.resume()
        engine.rendering = nil
        device.hold = false
        device.pending?(true)
        let started = phase == .playing || phase == .finished
        try await eventually { device.acceptedWAVs == (started ? 2 : 1) }
        let prior = LabelText.key(for: old.joined())
        let revised = LabelText.key(for: new.joined())
        let expected = started ? [prior, LabelText.key(for: last)] :
            (phase == .rendering ? [prior, revised] : [revised])
        check(engine.texts.map(LabelText.key(for:)) == expected && device.systemParts.isEmpty &&
              engine.texts.count == expected.count, "edit at \(phase) split=\(split) preserves one spoken opening")
        speaker.stop()
    }
}
