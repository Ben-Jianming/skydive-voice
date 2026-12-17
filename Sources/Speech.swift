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
    var onIdle: (() -> Void)? { get set }
    func preload() async throws
    func render(_ text: String) async throws -> Data
    func stop()
}

enum SerenaState: Equatable {
    case released, warming, loading, ready, constrained

    var title: String {
        switch self {
        case .released: return "模型已释放"
        case .warming: return "正在静默预热…"
        case .loading: return "正在加载模型…"
        case .ready: return "Serena 已就绪"
        case .constrained: return "内存紧张，暂用系统语音"
        }
    }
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
    private var preparation: Task<Void, Never>?
    private let pressure: MemoryPressureMonitor?
    private var constrained = false
    private(set) var useSerena = false
    private(set) var modelState: SerenaState = .released {
        didSet {
            guard oldValue != modelState else { return }
            pressure?.observe(modelState)
            modelChanged?(modelState)
        }
    }
    var modelChanged: ((SerenaState) -> Void)?
    var speed = 1.0
    var changed: ((Speaking?) -> Void)?
    var missingVoice: ((Language) -> Void)?
    var fallback: ((VoiceFailure) -> Void)?

    init(output: SpeechOutput, engine: MandarinEngine, pressure: MemoryPressureMonitor? = nil) {
        self.output = output
        self.engine = engine
        self.pressure = pressure
        engine.onIdle = { [weak self] in self?.modelState = .released }
        pressure?.changed = { [weak self] in self?.memoryPressureChanged($0) }
    }

    convenience init() {
        self.init(output: MacOutput(), engine: QwenVoice(), pressure: MemoryPressureMonitor())
    }

    func setSerena(_ enabled: Bool) {
        guard enabled != useSerena else { return }
        stop()
        useSerena = enabled
        if enabled { prepareSerena() }
        else { modelState = .released }
    }

    func prepareSerena() {
        guard useSerena, preparation == nil, request == nil, modelState != .ready else { return }
        if let current = pressure?.read() { constrained = current }
        guard !constrained else { modelState = .constrained; return }
        preparation = Task { [weak self, engine] in
            do {
                try Task.checkCancellation()
                try await engine.preload()
                guard let self, !Task.isCancelled else { return }
                self.preparation = nil
                self.modelState = .ready
                if !self.queue.isEmpty { self.advance() }
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.preparation = nil
                self.disableSerena(error as? VoiceFailure ?? .unavailable)
                // Any waiting reply is still at the front of the queue.
                if !self.queue.isEmpty { self.advance() }
            }
        }
        modelState = .warming
    }

    func memoryPressureChanged(_ elevated: Bool) {
        constrained = elevated
        guard useSerena else { return }
        if elevated {
            // Let an active synthesis finish. A playing WAV no longer needs MLX.
            guard request == nil else { return }
            releaseModel()
            if !queue.isEmpty { advance() }
        } else if modelState == .constrained {
            // Do not start a reload loop on alternating pressure notifications.
            modelState = .released
        }
    }

    private func releaseModel() {
        preparation?.cancel()
        preparation = nil
        engine.stop()
        modelState = constrained && useSerena ? .constrained : .released
    }

    private func disableSerena(_ failure: VoiceFailure) {
        useSerena = false
        releaseModel()
        fallback?(failure)
    }

    func read(_ replies: [String]) {
        if useSerena && (modelState == .released || modelState == .constrained),
           let current = pressure?.read() {
            constrained = current
            modelState = current ? .constrained : .released
        }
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
        releaseModel()
        modelState = .released
        output.stop()
        changed?(nil)
    }

    private func advance() {
        guard job == nil else { return }
        while let next = queue.first {
            let useModel = useSerena && next.canUseSerena && !constrained
            if useModel && preparation != nil {
                changed?(.requesting)
                return
            }
            let id = UUID()
            job = id
            queue.removeFirst()
            let part = next.passage
            if useModel {
                if modelState != .ready { modelState = .loading }
                changed?(.requesting)
                request = Task { [weak self, engine, speed] in
                    do {
                        try Task.checkCancellation()
                        let audio = try await engine.render(part.text)
                        guard let self, self.job == id, !Task.isCancelled else { return }
                        self.request = nil
                        if self.constrained { self.releaseModel() }
                        else { self.modelState = .ready }
                        if !self.output.wav(audio, speed: speed, done: { [weak self] ok in
                            self?.finish(id, part, failure: ok ? nil : .playback)
                        }) {
                            self.finish(id, part, failure: .playback)
                        } else if self.job == id {
                            // Report playback only after the audio device accepts it.
                            self.changed?(.serena)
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
            queue.insert(Job(passage: part, canUseSerena: false), at: 0)
            disableSerena(failure)
        }
        advance()
    }
}
