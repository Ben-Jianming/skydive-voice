import AVFoundation

// Opt-in integration check. Use the actual bilingual Serena voice and decode
// the final in-memory WAV, but never capture a screen or open a speaker.
@MainActor
private final class SilentOutput: SpeechOutput {
    var clips = [Data]()
    var systemParts = [Passage]()
    var complete: ((Bool) -> Void)?
    var durations = [TimeInterval]()
    var renderedAt: ContinuousClock.Instant?
    func system(_ part: Passage, speed: Double, done: @escaping () -> Void) -> Bool {
        systemParts.append(part)
        done()
        return true
    }
    func wav(_ data: Data, speed: Double, done: @escaping (Bool) -> Void) -> Bool {
        guard let player = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue),
              player.duration > 0, !player.isPlaying else { return false }
        clips.append(data)
        durations.append(player.duration)
        renderedAt = .now
        complete = done
        return true
    }
    func stop() { complete = nil }
}

@MainActor
private final class RecordingEngine: SerenaEngine {
    let engine: QwenVoice
    var onIdle: (() -> Void)? {
        get { engine.onIdle }
        set { engine.onIdle = newValue }
    }
    var texts = [String]()
    init(_ engine: QwenVoice) { self.engine = engine }
    func preload() async throws { try await engine.preload() }
    func render(_ text: String) async throws -> Data {
        texts.append(text)
        return try await engine.render(text)
    }
    func stop() { engine.stop() }
}

@main @MainActor
struct SerenaOnce {
    static func main() async throws {
        let project = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let root = project.appendingPathComponent(".runtime")
        let config = WorkerConfig(
            python: root.appendingPathComponent("venv/bin/python3.11"),
            script: project.appendingPathComponent("Qwen/worker.py"),
            profile: project.appendingPathComponent("Qwen/offline.sb"), root: root)
        let engine = QwenVoice(mock: config, startup: .seconds(45), synthesis: .seconds(18),
                               idle: .seconds(90), checkAccess: { try await $0.checkAccess() })
        let output = SilentOutput()
        let recording = RecordingEngine(engine)
        let speaker = Speaker(output: output, engine: recording)
        let start = ContinuousClock.now
        speaker.setSerena(true)
        defer { speaker.stop() }
        while speaker.modelState == .warming, ContinuousClock.now < start + .seconds(55) {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard speaker.modelState == .ready else { fail("preload", speaker: speaker) }
        print("warmup=\(start.duration(to: .now)) voice=Serena language=auto")
        for (name, text) in [("morning", Trial.bilingual), ("dialogue", Fixture.dialogue),
                             ("reverse", Fixture.reverse), ("english", Fixture.englishOnly),
                             ("mandarin", Trial.sentence), ("inline", Fixture.inline)] {
            try await verify(text, name: name, speaker: speaker, output: output, engine: recording)
        }
        guard engine.launchModes == [true] else { fail("unexpected restart", speaker: speaker) }
        print("PASS one offline worker, six fixed fixtures, one Serena call each, zero system speech, playback disabled")
    }

    private static func fail(_ message: String, speaker: Speaker) -> Never {
        print("FAIL \(message)")
        speaker.stop()
        exit(1)
    }

    private static func verify(_ text: String, name: String, speaker: Speaker,
                               output: SilentOutput, engine: RecordingEngine) async throws {
        output.clips = []
        output.durations = []
        output.renderedAt = nil
        engine.texts = []
        let full = LabelText(text: text, x: 142, y: 126)
        let early = LabelText(text: String(text.prefix(4)), x: 358, y: 183)
        let expected = Reply(text: text, key: full.key)
        var received = [Reply]()
        var failure: VoiceFailure?
        var sentAt: ContinuousClock.Instant?
        var states = [Speaking]()
        let buffer = ReplyBuffer { items in
            received += items
            sentAt = .now
            speaker.readReplies(items)
        }
        speaker.changed = { if let s = $0 { states.append(s) } }
        speaker.failure = { failure = $0 }
        let start = ContinuousClock.now
        buffer.update([], window: 1, readInitial: false)
        buffer.update([early], window: 1, readInitial: false)
        try await Task.sleep(for: .milliseconds(120))
        buffer.update([full, full], window: 1, readInitial: false)
        buffer.update([full], window: 2, readInitial: true)
        buffer.remove(window: 1)
        while output.clips.isEmpty, failure == nil, ContinuousClock.now < start + .seconds(70) {
            try await Task.sleep(for: .milliseconds(20))
        }
        if let failure { fail(failure.description, speaker: speaker) }
        guard let rendered = output.renderedAt, let sentAt, let data = output.clips.first,
              let end = output.complete else { fail("missing audio", speaker: speaker) }
        speaker.readReplies([expected])
        end(true)
        end(false)
        output.complete = nil
        buffer.update([], window: 2, readInitial: true)
        buffer.update([full], window: 3, readInitial: true)
        try await Task.sleep(for: .milliseconds(1000))
        try AudioMetrics.check(data)
        print("fixture=\(name) replies=\(received.count) Serena_calls=\(engine.texts.count) WAVs=\(output.clips.count)",
              "wav_seconds=\(output.durations) synthesis=\(sentAt.duration(to: rendered))",
              "total=\(start.duration(to: rendered))")
        guard received == [expected], failure == nil, speaker.useSerena, output.systemParts.isEmpty,
              engine.texts == [text], output.clips.count == 1, states.filter({ $0 == .serena }).count == 1
        else { fail("voice route or duplicate", speaker: speaker) }
    }
}
