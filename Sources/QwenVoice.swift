import Foundation

enum VoiceFailure: Error, Equatable {
    case model, packages, isolation, unavailable, timeout, protocolError, audio, playback, input

    var description: String {
        switch self {
        case .model: return "未找到完整的 6-bit 模型或校验失败"
        case .packages: return "本机 Python 环境不完整或版本不符"
        case .isolation: return "无法确认本机离线隔离"
        case .unavailable: return "Serena 未能启动或合成失败"
        case .timeout: return "本机合成超时"
        case .protocolError: return "本机合成响应异常"
        case .audio, .playback: return "音频无效或无法播放"
        case .input: return "不适用本机中文语音"
        }
    }
}

// Production has no host, URL, interpreter, speaker, file or command setting.
struct WorkerConfig {
    let python: URL
    let script: URL
    let profile: URL
    let root: URL

    static func installed() throws -> WorkerConfig {
        #if !arch(arm64)
        throw VoiceFailure.packages
        #else
        guard #available(macOS 26, *),
              let resources = Bundle.main.resourceURL else { throw VoiceFailure.packages }
        // .runtime/builds/Voice.<nonce>/Skydive Voice.app
        let build = Bundle.main.bundleURL.deletingLastPathComponent()
        let root = build.deletingLastPathComponent().deletingLastPathComponent()
        guard build.lastPathComponent.hasPrefix("Voice."),
              build.deletingLastPathComponent().lastPathComponent == "builds",
              root.lastPathComponent == ".runtime" else { throw VoiceFailure.packages }
        let package = resources.appendingPathComponent("Qwen")
        let config = WorkerConfig(
            python: root.appendingPathComponent("venv/bin/python3.11"),
            script: package.appendingPathComponent("worker.py"),
            profile: package.appendingPathComponent("offline.sb"), root: root)
        let files = FileManager.default
        guard files.isExecutableFile(atPath: "/usr/bin/sandbox-exec"),
              files.isReadableFile(atPath: config.profile.path),
              files.isReadableFile(atPath: config.script.path)
        else { throw VoiceFailure.isolation }
        guard files.isExecutableFile(atPath: config.python.path),
              files.fileExists(atPath: root.appendingPathComponent("venv/pyvenv.cfg").path)
        else { throw VoiceFailure.packages }
        // Only cheap existence checks on the UI thread. The worker validates the contents.
        for name in ["model.safetensors", "speech_tokenizer/model.safetensors", "config.json"] {
            guard files.isReadableFile(atPath: root.appendingPathComponent("model/" + name).path)
            else { throw VoiceFailure.model }
        }
        return config
        #endif
    }
}

@MainActor
final class QwenVoice: MandarinEngine {
    private let makeConfig: () throws -> WorkerConfig
    private let startup: Duration
    private let synthesis: Duration
    private let idle: Duration
    private var session: PipeSession?
    private var release: Task<Void, Never>?
    private var active: UUID?

    init() {
        makeConfig = WorkerConfig.installed
        startup = .seconds(45)
        synthesis = .seconds(18)
        idle = .seconds(90)
    }

    #if MOCK_TESTS
    init(mock: WorkerConfig, startup: Duration = .seconds(3),
         synthesis: Duration = .seconds(2), idle: Duration = .seconds(5)) {
        makeConfig = { mock }
        self.startup = startup
        self.synthesis = synthesis
        self.idle = idle
    }
    var hasWorker: Bool { session != nil }
    #endif

    static func preflight() -> VoiceFailure? {
        do { _ = try WorkerConfig.installed(); return nil }
        catch { return error as? VoiceFailure ?? .unavailable }
    }

    static func accepts(_ text: String) -> Bool {
        guard !text.isEmpty, text.unicodeScalars.count <= 96,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0)
                  && $0 != "\n" && $0 != "\r" && $0 != "\t" }),
              !text.contains("<|"), !text.contains("|>") else { return false }
        let parts = Passage.split(text)
        return parts.count == 1 && parts.first?.language == .mandarin
    }

    func render(_ text: String) async throws -> Data {
        try Task.checkCancellation()
        guard Self.accepts(text) else { throw VoiceFailure.input }
        guard active == nil else { throw VoiceFailure.unavailable }
        release?.cancel()
        let token = UUID()
        active = token
        defer { if active == token { active = nil } }
        do {
            let channel: PipeSession
            if let live = session, live.running {
                channel = live
            } else {
                session?.close()
                channel = try PipeSession(makeConfig())
                session = channel
                try await channel.handshake(timeout: startup)
            }
            try Task.checkCancellation()
            guard active == token else { throw CancellationError() }
            let wav = try await channel.synthesize(text, timeout: synthesis)
            guard active == token else { throw CancellationError() }
            release = Task { [weak self, idle] in
                do { try await Task.sleep(for: idle) } catch { return }
                if !Task.isCancelled { self?.stop() }
            }
            return wav
        } catch {
            // Never let a late failure from an old task tear down the new session.
            if active == token { stop() }
            throw error
        }
    }

    func stop() {
        active = nil
        release?.cancel()
        release = nil
        session?.close()
        session = nil
    }
}
