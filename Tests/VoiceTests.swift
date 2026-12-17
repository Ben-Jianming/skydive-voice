import Foundation

@MainActor
private final class FakeOutput: SpeechOutput {
    var events = [String]()
    var rates = [Double]()
    var missing: Language?
    var playback: Bool? = true
    var hold = false
    var pending: ((Bool) -> Void)?

    func system(_ part: Passage, speed: Double, done: @escaping () -> Void) -> Bool {
        events.append(part.text)
        rates.append(speed)
        if missing == part.language { return false }
        done()
        return true
    }
    func wav(_ data: Data, speed: Double, done: @escaping (Bool) -> Void) -> Bool {
        events.append("wav")
        rates.append(speed)
        guard let playback else { return false }
        if hold { pending = done } else { done(playback) }
        return true
    }
    func stop() {}
}

@MainActor
private final class FakeEngine: MandarinEngine {
    var texts = [String]()
    var failure: VoiceFailure?
    var delay = false
    func render(_ text: String) async throws -> Data {
        texts.append(text)
        if delay { try? await Task.sleep(for: .seconds(3)) }
        if let failure { throw failure }
        return Data([1])
    }
    func stop() {}
}

@main
@MainActor
struct VoiceTests {
    static var count = 0
    static let folder = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    static let scratch = URL(fileURLWithPath: CommandLine.arguments[1])
    static let python = URL(fileURLWithPath: CommandLine.arguments[2])

    static func check(_ ok: Bool, _ description: String, line: Int = #line) {
        guard ok else { print("FAIL line \(line) \(description)"); exit(1) }
        count += 1
    }

    static func eventually(_ condition: () -> Bool, line: Int = #line) async throws {
        let limit = ContinuousClock.now + .seconds(4)
        while !condition(), ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        check(condition(), "asynchronous callback", line: line)
    }

    static func config(_ mode: String) throws -> WorkerConfig {
        let root = scratch.appendingPathComponent(mode)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return WorkerConfig(
            python: python, script: folder.appendingPathComponent("Tests/mock_worker.py"),
            profile: folder.appendingPathComponent("Qwen/offline.sb"), root: root)
    }

    static func main() async {
        do {
            try await routing()
            try await pipes()
            print("PASS Swift \(count) checks (simulated speech only)")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    private static func routing() async throws {
        let out = FakeOutput()
        let fake = FakeEngine()
        let speaker = Speaker(output: out, engine: fake)
        let bilingual = "下午 3 点，see you!"
        let split = Passage.split(bilingual).map(\.text)
        check(split.count == 2, "bilingual split")
        speaker.read(["你好", "Hello", bilingual])
        check(fake.texts.isEmpty && out.events == ["你好", "Hello"] + split, "macOS default")
        speaker.setSerena(true)
        speaker.speed = 0.8
        out.events = []
        out.rates = []
        let long = String(repeating: "好", count: 97)
        let noisy = "文字<|测试|>"
        speaker.read(["Bonjour", bilingual, "123", long, noisy, Trial.sentence, "Done"])
        try await eventually { out.events.last == "Done" }
        check(fake.texts == [Trial.sentence], "pure Mandarin only")
        check(out.events == ["Bonjour"] + split + ["123", long, noisy, "wav", "Done"], "queue order")
        check(out.rates.allSatisfy { $0 == 0.8 }, "rate reaches both playback paths")
        check(QwenVoice.accepts("一百零一。") && QwenVoice.accepts("繁體第 3 課。"), "Han")
        for reject in ["", "abc", "123", noisy, long, "甲\u{0}乙", bilingual, "漢ＡＢＣ"] {
            check(!QwenVoice.accepts(reject), "reject unsuitable input")
        }

        var failures = [VoiceFailure]()
        speaker.fallback = { failures.append($0) }
        for problem in [VoiceFailure.model, .packages, .timeout, .isolation, .audio, .unavailable] {
            failures = []
            fake.texts = []
            out.events = []
            fake.failure = problem
            speaker.setSerena(true)
            speaker.read(["甲", "乙", "last"])
            try await eventually { out.events.last == "last" }
            check(failures == [problem] && !speaker.useSerena, "one failure disables until opt-in")
            check(fake.texts == ["甲"] && out.events == ["甲", "乙", "last"], "retry once and drain")
        }
        fake.failure = nil
        for mode: Bool? in [nil, false] {
            out.events = []
            out.playback = mode
            speaker.setSerena(true)
            speaker.read(["音乐"])
            try await eventually { !speaker.useSerena }
            check(out.events == ["wav", "音乐"] && failures.last == .playback, "playback fallback")
        }
        out.playback = true
        out.hold = true
        speaker.setSerena(true)
        out.events = []
        speaker.read(["开始", "不应播放"])
        try await eventually { out.pending != nil }
        speaker.stop()
        out.pending?(false)
        check(speaker.useSerena && out.events == ["wav"], "late player callback ignored")
        fake.texts = []
        fake.delay = true
        out.events = []
        speaker.read(["等一下", "旧任务"])
        try await eventually { fake.texts.count == 1 }
        speaker.setSerena(false)
        speaker.read(["继续"])
        try await Task.sleep(for: .milliseconds(25))
        check(out.events == ["继续"], "late synthesis ignored after switch")
        out.missing = .mandarin
        var missing: Language?
        speaker.missingVoice = { missing = $0 }
        speaker.read(["系统", "Next"])
        check(missing == .mandarin && out.events.last == "Next", "missing system voice does not block FIFO")
    }

    private static func pipes() async throws {
        let normal = try config("normal")
        // Use the shipping bootstrap with an empty fixture root. No packages or
        // model can be imported, and not a single byte is written to stdin.
        let empty = try config("empty")
        let missing = try PipeSession(WorkerConfig(
            python: python, script: folder.appendingPathComponent("Qwen/worker.py"),
            profile: empty.profile, root: empty.root))
        defer { missing.close() }
        do {
            try await missing.handshake(timeout: .seconds(3))
            check(false, "missing weights must not produce a ready handshake")
        } catch VoiceFailure.model { check(true, "empty bootstrap fails before receiving text") }
        let engine = QwenVoice(mock: normal, idle: .milliseconds(120))
        let one = try await engine.render("一。")
        let two = try await engine.render("二。")
        check(one.count == 4844 && two.count == 9644, "worker reused for two requests")
        for index in [0, 4, 8, 12, 16, 20, 22, 24, 28, 32, 34, 36, 40, 44] {
            var bad = one
            if index == 44 { bad.replaceSubrange(44..., with: Data(count: bad.count - 44)) }
            else { bad[index] ^= 1 }
            do { try VoiceWAV.validate(bad); check(false, "bad WAV accepted") }
            catch VoiceFailure.audio { check(true, "corrupt WAV rejected") }
        }
        try await eventually { !engine.hasWorker }
        let restarted = try await engine.render("重启")
        check(restarted.count == one.count, "release after idle")
        engine.stop()
        let failures: [(String, VoiceFailure)] = [
            ("DEPS", .packages), ("SAFE", .isolation), ("FILE", .model), ("FAIL", .unavailable),
            ("oops", .protocolError), ("loading", .timeout), ("oversize", .protocolError),
            ("error", .unavailable), ("broken", .audio), ("timeout", .timeout),
            ("truncated", .protocolError), ("exit", .protocolError),
        ]
        for (mode, expected) in failures {
            let failing = QwenVoice(mock: try config(mode),
                                    startup: mode == "loading" ? .milliseconds(120) : .seconds(3),
                                    synthesis: .milliseconds(200))
            do { _ = try await failing.render("模拟。"); check(false, "accepted \(mode)") }
            catch let error as VoiceFailure {
                check(error == expected && !failing.hasWorker, "\(mode) yielded \(error)")
            }
            failing.stop()
        }
        let slow = QwenVoice(mock: try config("timeout"))
        let job = Task { try await slow.render("模拟。") }
        try await eventually { slow.hasWorker }
        do { _ = try await slow.render("另一个。"); check(false, "concurrent requests") }
        catch VoiceFailure.unavailable { check(true, "single flight") }
        slow.stop()
        do { _ = try await job.value; check(false, "stale response") }
        catch is CancellationError { check(!slow.hasWorker, "interrupt pending request") }

        // Simulate frames after OCR. No real windows, audio devices or screen text.
        let out = FakeOutput()
        let speaker = Speaker(output: out, engine: engine)
        speaker.setSerena(true)
        var tracker = ReplyTracker(readInitial: false)
        let old = LabelText(text: "原有内容", x: 150, y: 30)
        var fresh = LabelText(text: "模拟新回复。", x: 150, y: 80)
        speaker.read(tracker.update([old], at: 0))
        speaker.read(tracker.update([old, fresh], at: 1))
        fresh = LabelText(text: fresh.text, x: fresh.x + 5, y: fresh.y)
        speaker.read(tracker.update([old, fresh], at: 2))
        speaker.read(["English"])
        try await eventually { out.events.last == "English" }
        check(out.events == ["wav", "English"] && speaker.useSerena, "bubble to pipe, exactly once")
        speaker.stop()
        let broken = QwenVoice(mock: try config("broken"))
        let fallback = Speaker(output: out, engine: broken)
        fallback.setSerena(true)
        out.events = []
        fallback.read(["模拟。", "接下来。", "Done"])
        try await eventually { out.events.last == "Done" }
        check(out.events == ["模拟。", "接下来。", "Done"] && !fallback.useSerena,
              "corrupt pipe frame falls back in order")
    }
}
