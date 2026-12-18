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
    case requesting, serena, waiting
    var title: String {
        switch self {
        case .system(.mandarin): return "正在朗读 · 系统普通话"
        case .system(.english): return "正在朗读 · 系统英语"
        case .requesting: return "正在本机合成语音…"
        case .serena: return "正在朗读 · Serena"
        case .waiting: return "等待 Serena 恢复…"
        }
    }
}

@MainActor protocol SpeechOutput: AnyObject {
    func system(_ part: Passage, speed: Double, done: @escaping () -> Void) -> Bool
    // false = no audio was started, safe to fall back. After accepting a WAV,
    // even a failed completion may follow audible samples. Never replay it.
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
protocol SerenaEngine: AnyObject {
    var onIdle: (() -> Void)? { get set }
    func preload() async throws
    func render(_ text: String) async throws -> Data
    func stop()
}

enum SerenaState: Equatable {
    case released, warming, loading, ready, constrained, failed

    var title: String {
        switch self {
        case .released: return "模型已释放"
        case .warming: return "正在静默预热…"
        case .loading: return "正在加载模型…"
        case .ready: return "Serena 已就绪"
        case .constrained: return "内存紧张，等待恢复"
        case .failed: return "Serena 已暂停"
        }
    }
}

enum Trial {
    // Used for both voices and the offline benchmark. Never populated from OCR.
    static let bilingual = "今天的风很轻，good morning。"
    static let sentence = "今天的天气真不错。等忙完了，我们一起去河边散散步，好吗？"
}

@MainActor
final class Speaker {
    private let output: SpeechOutput
    private let engine: SerenaEngine
    private let pressure: MemoryPressureMonitor?
    private var queue = SpeechQueue()
    private var job: UUID?
    private var activeKeys = Set<String>()
    private var prepared: (clip: SpeechQueue.Clip, audio: Data)?
    private var request: Task<Void, Never>?
    private var preparation: Task<Void, Never>?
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
    var failure: ((VoiceFailure) -> Void)?
    var interruptedPlayback: (() -> Void)?

    init(output: SpeechOutput, engine: SerenaEngine, pressure: MemoryPressureMonitor? = nil) {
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
    }

    func prepareSerena() {
        guard useSerena, preparation == nil, request == nil,
              modelState == .released || modelState == .constrained else { return }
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
                self.hold(error as? VoiceFailure ?? .unavailable)
            }
        }
        modelState = .warming
    }

    func memoryPressureChanged(_ elevated: Bool) {
        constrained = elevated
        guard useSerena, modelState != .failed else { return }
        if elevated {
            // Let the active inference finish. An accepted WAV is independent of MLX.
            guard request == nil else { return }
            releaseModel()
            if !queue.isEmpty { advance() }
        } else if modelState == .constrained {
            modelState = .released
            // Reload only for a waiting request, never in a pressure loop.
            if !queue.isEmpty { advance() }
        }
    }

    private func releaseModel() {
        preparation?.cancel()
        preparation = nil
        engine.stop()
        modelState = constrained && useSerena ? .constrained : .released
    }

    // A failure must not introduce a different speaker into a reply. Keep
    // unstarted work available for an explicit retry or user-chosen fallback.
    private func hold(_ reason: VoiceFailure) {
        engine.stop()
        modelState = .failed
        if job == nil { changed?(nil) }
        failure?(reason)
    }

    func retrySerena() {
        guard useSerena, modelState == .failed else { return }
        modelState = .released
        refreshPressure()
        if queue.isEmpty { prepareSerena() } else { advance() }
    }

    func useSystemForWaiting() {
        guard useSerena, modelState == .failed else { return }
        useSerena = false
        prepared = nil
        queue.useSystem()
        modelState = .released
        advance()
    }

    private func refreshPressure() {
        guard useSerena && (modelState == .released || modelState == .constrained) else { return }
        if let current = pressure?.read() { constrained = current }
        modelState = constrained ? .constrained : .released
    }

    // Explicit previews are repeatable. Only automatic replies have keys.
    func read(_ replies: [String]) {
        enqueue(replies.map { (text: $0, key: nil, edit: nil) })
    }

    func readReplies(_ replies: [Reply]) {
        enqueue(replies.map { (text: $0.text, key: $0.key, edit: $0.edit) })
    }

    private func enqueue(_ replies: [(text: String, key: String?, edit: Reply.Edit?)]) {
        guard !replies.isEmpty else { return }
        refreshPressure()
        let batch = UUID()
        for (text, key, edit) in replies {
            if let key, activeKeys.contains(key) { continue }
            let accepted = queue.append(text, key: key, edit: edit, batch: key == nil ? UUID() : batch,
                                        serena: useSerena)
            if !accepted && useSerena { failure?(.input) }
        }
        advance()
    }

    func stop() {
        job = nil
        activeKeys.removeAll()
        request?.cancel()
        request = nil
        prepared = nil
        queue.clear()
        releaseModel()
        modelState = .released
        output.stop()
        changed?(nil)
    }

    private func advance() {
        if request != nil {
            if job == nil { changed?(.requesting) }
            return
        }
        guard modelState != .failed else {
            if job == nil { changed?(nil) }
            return
        }
        if let ready = prepared {
            if queue.isCurrent(ready.clip) {
                guard job == nil else { return }
                prepared = nil
                play(ready.clip, audio: ready.audio)
                return
            }
            prepared = nil
        }
        while let clip = queue.next() {
            if let language = clip.system {
                guard job == nil else { return }
                let id = begin(clip)
                let part = Passage(language: language, text: clip.text)
                if output.system(part, speed: speed, done: { [weak self] in self?.finish(id) }) {
                    if job == id { changed?(.system(language)) }
                    return
                }
                job = nil
                activeKeys.removeAll()
                missingVoice?(language)
                continue
            }
            // At most one lookahead, only for automatic reading.
            guard job == nil || clip.automatic else { return }
            if job == nil { changed?(constrained ? .waiting : .requesting) }
            if !constrained && preparation == nil { stage(clip) }
            return
        }
        if job == nil { changed?(nil) }
    }

    private func stage(_ clip: SpeechQueue.Clip) {
        if modelState == .released { modelState = .loading }
        request = Task { [weak self, engine] in
            do {
                try Task.checkCancellation()
                let audio = try await engine.render(clip.text)
                guard let self, !Task.isCancelled else { return }
                self.request = nil
                if self.queue.isCurrent(clip) { self.prepared = (clip, audio) }
                if self.constrained { self.releaseModel() }
                else { self.modelState = .ready }
                self.advance()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.request = nil
                if self.queue.isCurrent(clip) { self.hold(error as? VoiceFailure ?? .unavailable) }
                else {
                    self.releaseModel()
                    self.advance()
                }
            }
        }
    }

    private func begin(_ clip: SpeechQueue.Clip) -> UUID {
        let id = UUID()
        job = id
        queue.take(clip)
        activeKeys = clip.keys
        return id
    }

    private func play(_ clip: SpeechQueue.Clip, audio: Data) {
        let id = begin(clip)
        let started = output.wav(audio, speed: speed) { [weak self] ok in
            self?.finish(id, interrupted: !ok)
        }
        guard job == id else { return }
        if started {
            changed?(.serena)
            advance()
        } else {
            // Only a rejected start is safe to retry. Preserve the exact WAV.
            job = nil
            activeKeys.removeAll()
            queue.restore(clip)
            prepared = (clip, audio)
            hold(.playback)
        }
    }

    private func finish(_ id: UUID, interrupted: Bool = false) {
        guard job == id else { return }
        job = nil
        activeKeys.removeAll()
        if interrupted { interruptedPlayback?() }
        advance()
    }
}
