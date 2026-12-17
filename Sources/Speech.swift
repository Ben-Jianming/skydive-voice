import AVFoundation

enum Voice {
    static func utterance(_ passage: Passage, speed: Double) -> AVSpeechUtterance? {
        guard let voice = AVSpeechSynthesisVoice(language: passage.language.rawValue) else { return nil }
        let speech = AVSpeechUtterance(string: passage.text)
        speech.voice = voice
        speech.rate = AVSpeechUtteranceDefaultSpeechRate * Float(speed)
        speech.postUtteranceDelay = 0.08
        return speech
    }
}

enum Speaking: Equatable {
    case system(Language)
    case requesting, serena
    var title: String {
        switch self {
        case .system(.mandarin): return "正在朗读普通话"
        case .system(.english): return "正在朗读英语"
        case .requesting: return "正在本机合成语音…"
        case .serena: return "正在朗读 · Serena"
        }
    }
}

@MainActor protocol SpeechOutput: AnyObject {
    func system(_ part: Passage, speed: Double, done: @escaping () -> Void) -> Bool
    func wav(_ data: Data, speed: Double, done: @escaping (Bool) -> Void) -> Bool
    func stop()
}

@MainActor
final class MacOutput: NSObject, SpeechOutput, AVSpeechSynthesizerDelegate, AVAudioPlayerDelegate {
    private let synth = AVSpeechSynthesizer()
    private var active: AVSpeechUtterance?
    private var player: AVAudioPlayer?
    private var completion: ((Bool) -> Void)?

    override init() {
        super.init()
        synth.delegate = self
    }

    func system(_ part: Passage, speed: Double, done: @escaping () -> Void) -> Bool {
        guard let u = Voice.utterance(part, speed: speed) else { return false }
        active = u
        completion = { _ in done() }
        synth.speak(u)
        return true
    }

    func wav(_ data: Data, speed: Double, done: @escaping (Bool) -> Void) -> Bool {
        guard let p = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue),
            p.duration > 0, p.prepareToPlay()
        else { return false }
        p.enableRate = true
        p.rate = Float(speed)
        p.delegate = self
        player = p
        completion = done
        if p.play() { return true }
        player = nil
        completion = nil
        return false
    }

    func stop() {
        completion = nil
        active = nil
        player?.stop()
        player = nil
        synth.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        finished(ObjectIdentifier(u), ok: true)
    }
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        finished(ObjectIdentifier(u), ok: false)
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        finished(ObjectIdentifier(player), ok: flag)
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        finished(ObjectIdentifier(player), ok: false)
    }
    private nonisolated func finished(_ id: ObjectIdentifier, ok: Bool) {
        Task { @MainActor in
            guard self.active.map(ObjectIdentifier.init) == id || self.player.map(ObjectIdentifier.init) == id
            else { return }
            self.active = nil
            self.player = nil
            let callback = self.completion
            self.completion = nil
            callback?(ok)
        }
    }
}

@MainActor
protocol MandarinEngine: AnyObject {
    func render(_ text: String) async throws -> Data
    func stop()
}

enum Trial {
    // Used for both voices and the offline benchmark. Never populated from OCR.
    static let sentence = "今天的天气真不错。等忙完了，我们一起去河边散散步，好吗？"
}

@MainActor
final class Speaker {
    private let output: SpeechOutput
    private let engine: MandarinEngine
    private struct Job {
        let passage: Passage
        let canUseSerena: Bool
    }
    private var queue = [Job]()
    private var job: UUID?
    private var request: Task<Void, Never>?
    private(set) var useSerena = false
    var speed = 1.0
    var changed: ((Speaking?) -> Void)?
    var missingVoice: ((Language) -> Void)?
    var fallback: ((VoiceFailure) -> Void)?

    init(output: SpeechOutput, engine: MandarinEngine) {
        self.output = output
        self.engine = engine
    }

    convenience init() { self.init(output: MacOutput(), engine: QwenVoice()) }

    func setSerena(_ enabled: Bool) {
        guard enabled != useSerena else { return }
        stop()
        useSerena = enabled
    }

    func read(_ replies: [String]) {
        for text in replies {
            let parts = Passage.split(text)
            // A Chinese fragment in a bilingual reply must not opt the reply into Qwen.
            for part in parts {
                let eligible = useSerena && parts.count == 1 && part.language == .mandarin
                    && QwenVoice.accepts(part.text)
                queue.append(Job(passage: part, canUseSerena: eligible))
            }
        }
        advance()
    }

    func stop() {
        job = nil
        request?.cancel()
        request = nil
        queue.removeAll()
        engine.stop()
        output.stop()
        changed?(nil)
    }

    private func advance() {
        guard job == nil else { return }
        while !queue.isEmpty {
            let id = UUID()
            job = id
            let next = queue.removeFirst()
            let part = next.passage
            if useSerena && next.canUseSerena {
                changed?(.requesting)
                request = Task { [weak self, engine, speed] in
                    do {
                        try Task.checkCancellation()
                        let audio = try await engine.render(part.text)
                        guard let self, self.job == id, !Task.isCancelled else { return }
                        self.request = nil
                        self.changed?(.serena)
                        if !self.output.wav(audio, speed: speed, done: { [weak self] ok in
                            self?.finish(id, part, failure: ok ? nil : .playback)
                        }) {
                            self.finish(id, part, failure: .playback)
                        }
                    } catch {
                        guard !Task.isCancelled else { return }
                        self?.finish(id, part, failure: error as? VoiceFailure ?? .unavailable)
                    }
                }
                return
            }
            changed?(.system(part.language))
            if output.system(part, speed: speed, done: { [weak self] in
                self?.finish(id, part, failure: nil)
            }) { return }
            job = nil
            missingVoice?(part.language)
        }
        changed?(nil)
    }

    private func finish(_ id: UUID, _ part: Passage, failure: VoiceFailure?) {
        guard job == id else { return }
        job = nil
        request = nil
        if let failure {
            engine.stop()
            useSerena = false
            queue.insert(Job(passage: part, canUseSerena: false), at: 0)
            fallback?(failure)
        }
        advance()
    }
}
