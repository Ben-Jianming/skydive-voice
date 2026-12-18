import Foundation

@MainActor
final class FakeOutput: SpeechOutput {
    var events = [String]()
    var rates = [Double]()
    var systemParts = [Passage]()
    var holdSystem = false
    var pendingSystem: (() -> Void)?
    var missing: Language?
    var playback: Bool? = true
    var hold = false
    var pending: ((Bool) -> Void)?
    var acceptedWAVs = 0
    var audio = [Data]()

    func system(_ part: Passage, speed: Double, done: @escaping () -> Void) -> Bool {
        systemParts.append(part)
        events.append(part.text)
        rates.append(speed)
        if missing == part.language { return false }
        if holdSystem { pendingSystem = done } else { done() }
        return true
    }
    func wav(_ data: Data, speed: Double, done: @escaping (Bool) -> Void) -> Bool {
        events.append("wav")
        rates.append(speed)
        guard let playback else { return false }
        acceptedWAVs += 1
        audio.append(data)
        if hold { pending = done } else { done(playback) }
        return true
    }
    func stop() {}
}

@MainActor
final class FakeEngine: SerenaEngine {
    var onIdle: (() -> Void)?
    var preloads = 0
    var holdPreload = false
    var pending: [CheckedContinuation<Void, Error>] = []
    var stops = 0
    var holdRender = false
    var rendering: CheckedContinuation<Void, Never>?
    var texts = [String]()
    var failure: VoiceFailure?
    var audio = Data([1])
    var onRender: ((String) -> Void)?
    var delay = false
    func preload() async throws {
        preloads += 1
        if holdPreload { try await withCheckedThrowingContinuation { pending.append($0) } }
    }
    func render(_ text: String) async throws -> Data {
        texts.append(text)
        onRender?(text)
        if holdRender { await withCheckedContinuation { rendering = $0 } }
        if delay { try? await Task.sleep(for: .seconds(3)) }
        if let failure { throw failure }
        return audio
    }
    func stop() { stops += 1 }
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
            if CommandLine.arguments.last == "--probe-lease" {
                do {
                    let lock = try ReaderLease(directory: scratch)
                    withExtendedLifetime(lock) { exit(0) }
                } catch ReaderLease.Failure.busy { exit(2) }
            }
            try installLocations()
            try readerCoordination()
            replySequences()
            try await automaticSpeech()
            try await routing()
            try await mixedReplies()
            mixedReflow()
            try await continuousSpeech()
            try await pipes()
            try await preloadLifecycle()
            try await pressureChecks()
            try await warmPipes()
            try await fileAccess()
            print("PASS Swift \(count) checks (simulated speech only)")
        } catch {
            print("FAIL \(error)")
            exit(1)
        }
    }

    private static func installLocations() throws {
        let support = scratch.appendingPathComponent("用户/Library/Application Support")
        let expected = support.appendingPathComponent("Skydive Voice/runtime")
        let project = scratch.appendingPathComponent("Project/.runtime")
        let localApp = project.appendingPathComponent("builds/Voice.xxxxxx/Skydive Voice.app")
        let apps = scratch.appendingPathComponent("Applications/Skydive Voice.app")
        let preview = "local.skydive-voice.preview.v024"
        for app in [apps, localApp, scratch.appendingPathComponent("Downloads/改名.app")] {
            let root = try WorkerConfig.runtimeRoot(id: WorkerConfig.distributionID, app: app, support: support)
            check(root.path == expected.path, "DMG ignores neighboring runtimes")
        }
        let original = try WorkerConfig.runtimeRoot(id: preview, app: localApp, support: nil)
        check(original.path == project.path, "preview keeps the project runtime")
        let invalid: [(String?, URL, URL?)] = [
            (preview, apps, support), (nil, localApp, support), ("unrecognized", localApp, support),
            (WorkerConfig.distributionID, localApp, nil),
        ]
        for (id, app, location) in invalid {
            do {
                _ = try WorkerConfig.runtimeRoot(id: id, app: app, support: location)
                check(false, "unknown location should not resolve")
            } catch is VoiceFailure { check(true, "no runtime fallback to an untrusted path") }
        }
        check(!FileManager.default.fileExists(atPath: support.path), "lookup creates no files")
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
        out.systemParts = []
        let long = String(repeating: "好", count: 97)
        let noisy = "文字<|测试|>"
        var failures = [VoiceFailure]()
        speaker.failure = { failures.append($0) }
        speaker.read(["Bonjour", bilingual, "123", long, noisy, Trial.sentence, "Done"])
        try await eventually { out.acceptedWAVs == 7 }
        check(fake.texts == ["Bonjour", bilingual, "123", String(long.prefix(49)), String(long.suffix(48)),
                             Trial.sentence, "Done"], "Serena receives every language, in order")
        check(out.systemParts.isEmpty && failures == [.input], "unsupported content never changes voice")
        check(out.rates.allSatisfy { $0 == 0.8 }, "rate reaches the WAV player exactly once")
        for valid in ["一百零一。", "繁體第 3 課。", "abc", "123", bilingual, "漢ＡＢＣ", "café"] {
            check(QwenVoice.accepts(valid), "supported bilingual input")
        }
        for reject in ["", "...", noisy, long, "甲\u{0}乙", "英\u{202e}文"] {
            check(!QwenVoice.accepts(reject), "reject unsuitable input")
        }

        for problem in [VoiceFailure.model, .packages, .timeout, .isolation, .audio, .unavailable] {
            failures = []
            fake.texts = []
            out.events = []
            fake.failure = problem
            speaker.setSerena(true)
            speaker.read(["甲", "乙", "last"])
            try await eventually { speaker.modelState == .failed }
            check(speaker.useSerena && out.events.isEmpty, "failure never switches to system by itself")
            speaker.useSystemForWaiting()
            try await eventually { out.events.last == "last" }
            check(failures == [problem] && !speaker.useSerena, "explicit fallback switches mode")
            check(fake.texts == ["甲"] && out.events == ["甲", "乙", "last"], "retry once and drain")
        }
        fake.failure = nil
        out.events = []
        out.playback = nil
        speaker.setSerena(true)
        speaker.read(["音乐"])
        try await eventually { speaker.modelState == .failed }
        speaker.useSystemForWaiting()
        check(out.events == ["wav", "音乐"] && failures.last == .playback, "failed start falls back")
        out.events = []
        out.playback = false
        speaker.setSerena(true)
        speaker.read(["音乐", "Next"])
        try await eventually { out.events.count == 2 }
        check(out.events == ["wav", "wav"] && speaker.useSerena && fake.texts.suffix(2) == ["音乐", "Next"],
              "late interruption never repeats")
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

    private static func preloadLifecycle() async throws {
        let fake = FakeEngine()
        let out = FakeOutput()
        let speaker = Speaker(output: out, engine: fake)
        var failures = [VoiceFailure]()
        speaker.failure = { failures.append($0) }
        fake.holdPreload = true
        speaker.prepareSerena()
        check(fake.preloads == 0 && speaker.modelState == .released, "default is off")
        speaker.setSerena(true)
        speaker.prepareSerena()
        speaker.setSerena(true)
        try await eventually { fake.pending.count == 1 }
        check(speaker.modelState == .warming && out.events.isEmpty, "opt-in is silent")
        speaker.read(["Hello", "一", "two", "三"])
        check(out.events.isEmpty && fake.texts.isEmpty, "both languages wait for the same voice")
        fake.pending.removeFirst().resume()
        try await eventually { out.events.count == 4 }
        speaker.prepareSerena()
        check(out.events == ["wav", "wav", "wav", "wav"] && fake.texts == ["Hello", "一", "two", "三"]
              && fake.preloads == 1 && speaker.modelState == .ready, "one preload, FIFO, no replay")

        // A pause cancels the queued reply. A late error must not poison a new session.
        speaker.stop()
        check(speaker.useSerena && speaker.modelState == .released, "pause frees the model")
        speaker.prepareSerena()
        try await eventually { fake.pending.count == 1 }
        speaker.read(["过期"])
        speaker.setSerena(false)
        speaker.setSerena(true)
        try await eventually { fake.pending.count == 2 }
        fake.pending.removeFirst().resume(throwing: VoiceFailure.timeout)
        fake.pending.removeFirst().resume()
        try await eventually { speaker.modelState == .ready }
        check(speaker.useSerena && failures.isEmpty && out.events.count == 4, "stale preload ignored")
        speaker.memoryPressureChanged(true)
        check(speaker.modelState == .constrained, "release idle model on warning")
        speaker.prepareSerena()
        speaker.read(["内存"])
        check(out.events.count == 4 && fake.preloads == 3, "wait without changing voices under pressure")
        speaker.memoryPressureChanged(false)
        try await eventually { out.events.count == 5 }
        check(fake.texts.last == "内存" && fake.preloads == 3, "resume directly, no reload loop")
        speaker.stop()
        speaker.prepareSerena()
        try await eventually { fake.pending.count == 1 }
        speaker.read(["保留", "next"])
        speaker.memoryPressureChanged(true)
        fake.pending.removeFirst().resume()
        await Task.yield()
        check(out.events.count == 5 && speaker.modelState == .constrained
              && speaker.useSerena, "pressure during warmup preserves each queued reply")
        speaker.memoryPressureChanged(false)
        speaker.read(["恢复"])
        try await eventually { out.events.count == 8 }
        check(fake.texts.suffix(3) == ["保留", "next", "恢复"] && fake.preloads == 4 &&
              out.systemParts.isEmpty, "resume queued replies using Serena only")
        speaker.stop()
        speaker.prepareSerena()
        try await eventually { fake.pending.count == 1 }
        speaker.read(["甲", "乙", "end"])
        fake.pending.removeFirst().resume(throwing: VoiceFailure.model)
        try await eventually { speaker.modelState == .failed }
        speaker.useSystemForWaiting()
        check(failures == [.model] && out.events.suffix(3) == ["甲", "乙", "end"]
              && fake.texts.last == "恢复", "failed preload falls back once in order")
        let count = out.events.count
        speaker.setSerena(true)
        try await eventually { fake.pending.count == 1 }
        fake.pending.removeFirst().resume(throwing: VoiceFailure.packages)
        try await eventually { speaker.modelState == .failed }
        check(failures == [.model, .packages] && out.events.count == count, "no audio on idle failure")
    }

    private static func pressureChecks() async throws {
        let fake = FakeEngine()
        let out = FakeOutput()
        var readings = [true, false, false, true, false, true, true, false]
        var events = [SerenaState]()
        let monitor = MemoryPressureMonitor(interval: .milliseconds(20)) {
            readings.isEmpty ? nil : readings.removeFirst()
        }
        let speaker = Speaker(output: out, engine: fake, pressure: monitor)
        speaker.modelChanged = { events.append($0) }
        speaker.setSerena(true)
        check(speaker.modelState == .constrained && fake.preloads == 0, "check memory before preload")
        try await eventually { speaker.modelState == .released }
        speaker.prepareSerena()
        try await eventually { readings.isEmpty }
        check(events == [.constrained, .released, .warming, .ready, .constrained, .released],
              "two consecutive warnings release the model even without a dispatch notification")
        check(fake.preloads == 1 && fake.stops == 2 && out.events.isEmpty, "no warning reload loop")
        // A missing optional pressure counter must not block normal reading.
        fake.holdRender = true
        speaker.read(["首句", "下一句"])
        try await eventually { fake.rendering != nil }
        speaker.memoryPressureChanged(true)
        check(fake.stops == 2 && out.events.isEmpty, "do not interrupt an active render")
        fake.rendering?.resume()
        fake.rendering = nil
        try await eventually { speaker.modelState == .constrained }
        check(out.events == ["wav"] && fake.stops == 3 && speaker.useSerena,
              "release after synthesis without handing the next reply to macOS")
        speaker.setSerena(false)
        check(speaker.modelState == .released && !speaker.useSerena, "switch off while under pressure")
    }

    private static func warmPipes() async throws {
        let out = FakeOutput()
        let engine = QwenVoice(mock: try config("delayed"))
        let speaker = Speaker(output: out, engine: engine)
        speaker.setSerena(true)
        speaker.read(["中文", "English", "测试"])
        try await eventually { out.events.count == 3 }
        check(engine.launchModes == [true] && out.events == ["wav", "wav", "wav"]
              && speaker.modelState == .ready, "reply during handshake waits for single pipe")
        speaker.stop()
        check(!engine.hasWorker, "pause closes warm worker")
        speaker.prepareSerena()
        try await eventually { engine.hasWorker }
        speaker.setSerena(false)
        check(!engine.hasWorker && speaker.modelState == .released, "disable during preload closes pipe")

        let normal = QwenVoice(mock: try config("normal"), idle: .milliseconds(180))
        let repeatable = Speaker(output: out, engine: normal)
        repeatable.setSerena(true)
        try await eventually { repeatable.modelState == .ready }
        check(normal.hasWorker && out.events.count == 3, "ready with no audible preview")
        try await eventually { repeatable.modelState == .released }
        check(!normal.hasWorker && repeatable.useSerena, "preload alone arms idle release")
        repeatable.read(["再次合成"])
        try await eventually { out.events.count == 4 }
        check(normal.launchModes == [true, false] && out.events.last == "wav", "restart skips warmup")
        repeatable.stop()
        let timeout = QwenVoice(mock: try config("loading"), startup: .milliseconds(100))
        let failure = Speaker(output: out, engine: timeout)
        var reason: VoiceFailure?
        failure.failure = { reason = $0 }
        failure.setSerena(true)
        failure.read(["超时", "finish"])
        try await eventually { reason != nil }
        check(failure.useSerena && out.events.count == 4, "timeout stays silent")
        failure.useSystemForWaiting()
        check(reason == .timeout && !timeout.hasWorker && !failure.useSerena
              && out.events.suffix(2) == ["超时", "finish"], "warmup timeout drains once")
    }

    private static func fileAccess() async throws {
        let fixture = try config("normal")
        do { try await fixture.checkAccess(); check(false, "missing access fixture") }
        catch VoiceFailure.access { check(true, "unreadable model reports a file error") }
        let model = fixture.root.appendingPathComponent("model")
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: model.appendingPathComponent("config.json"))
        let allowed = QwenVoice(mock: fixture, startup: .seconds(1)) { config in
            // Simulate a user decision taking longer than the handshake budget.
            try await Task.sleep(for: .milliseconds(1100))
            try await config.checkAccess()
        }
        try await allowed.preload()
        check(allowed.hasWorker && allowed.launchModes == [true], "access wait precedes handshake clock")
        allowed.stop()
        let denied = QwenVoice(mock: fixture) { _ in throw VoiceFailure.access }
        let out = FakeOutput()
        let fallback = Speaker(output: out, engine: denied)
        var reason: VoiceFailure?
        fallback.failure = { reason = $0 }
        fallback.setSerena(true)
        fallback.read(["保留"])
        try await eventually { reason != nil }
        check(fallback.useSerena && out.events.isEmpty, "access denial never changes voice automatically")
        fallback.useSystemForWaiting()
        check(reason == .access && out.events == ["保留"] && denied.launchModes.isEmpty,
              "denied access uses macOS before starting Python")

        var decision: CheckedContinuation<Void, Never>?
        let waiting = QwenVoice(mock: fixture) { _ in
            await withCheckedContinuation { decision = $0 }
        }
        let task = Task { try await waiting.preload() }
        try await eventually { decision != nil }
        waiting.stop()
        decision?.resume()
        do { try await task.value; check(false, "late file decision accepted") }
        catch is CancellationError { check(waiting.launchModes.isEmpty, "no launch after stop") }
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
        var tracker = ReplyTracker()
        let old = LabelText(text: "原有内容", x: 150, y: 30)
        var fresh = LabelText(text: "模拟新回复。", x: 150, y: 80)
        tracker.update([old], window: 1, readInitial: false, at: 0)
        tracker.update([old, fresh], window: 1, readInitial: false, at: 1)
        speaker.readReplies(tracker.takeReady(at: 1.8))
        fresh = LabelText(text: fresh.text, x: fresh.x + 5, y: fresh.y)
        tracker.update([old, fresh], window: 1, readInitial: false, at: 2)
        speaker.readReplies(tracker.takeReady(at: 3))
        speaker.read(["English"])
        try await eventually { out.events.count == 2 }
        check(out.events == ["wav", "wav"] && speaker.useSerena, "bubble to pipe, exactly once")
        speaker.stop()
        let broken = QwenVoice(mock: try config("broken"))
        let fallback = Speaker(output: out, engine: broken)
        fallback.setSerena(true)
        out.events = []
        fallback.read(["模拟。", "接下来。", "Done"])
        try await eventually { fallback.modelState == .failed }
        check(out.events.isEmpty, "corrupt frame cannot silently lead to a second voice")
        fallback.useSystemForWaiting()
        try await eventually { out.events.last == "Done" }
        check(out.events == ["模拟。", "接下来。", "Done"] && !fallback.useSerena,
              "corrupt pipe frame falls back in order")
    }
}
