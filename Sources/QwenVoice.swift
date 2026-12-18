import Foundation

enum VoiceFailure: Error, Equatable {
    case model, access, packages, isolation, unavailable, timeout, protocolError, audio, playback, input
    case unsupported, setup

    var description: String {
        switch self {
        case .unsupported: return "Serena 需要 Apple 芯片和 macOS 26 或更高版本"
        case .setup: return "尚未配置 Serena，请查看「使用说明」"
        case .model: return "未找到完整的 6-bit 模型或校验失败"
        case .access: return "无法读取模型，请检查文件和所在文件夹的访问权限"
        case .packages: return "本机 Python 环境不完整或版本不符"
        case .isolation: return "无法确认本机离线隔离"
        case .unavailable: return "Serena 未能启动或合成失败"
        case .timeout: return "本机合成超时"
        case .protocolError: return "本机合成响应异常"
        case .audio, .playback: return "音频无效或无法播放"
        case .input: return "Serena 无法朗读这段文字"
        }
    }
}

// Production has no host, URL, interpreter, speaker, file or command setting.
struct WorkerConfig: Sendable {
    static let distributionID = "io.github.ben-jianming.SkydiveVoice"

    let python: URL
    let script: URL
    let profile: URL
    let root: URL

    // Opening the local model can wait for the user's Documents folder decision.
    // Do this off the main thread and before a timed worker handshake. Never
    // alter permissions or read reply text as part of the access check.
    func checkAccess() async throws {
        let url = root.appendingPathComponent("model/config.json")
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    guard (try url.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true
                    else { throw VoiceFailure.access }
                    let file = try FileHandle(forReadingFrom: url)
                    try file.close()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: VoiceFailure.access)
                }
            }
        }
    }

    // Moving the downloaded app must never select an interpreter next to it.
    // Only a project build may use its original private .runtime directory.
    static func runtimeRoot(id: String?, app: URL, support: URL?) throws -> URL {
        if id == distributionID {
            guard let support, support.isFileURL else { throw VoiceFailure.access }
            return support.appendingPathComponent("Skydive Voice/runtime", isDirectory: true)
        }
        let build = app.deletingLastPathComponent()
        let root = build.deletingLastPathComponent().deletingLastPathComponent()
        guard id == "local.skydive-voice.preview.v024", app.isFileURL,
              build.lastPathComponent.hasPrefix("Voice."),
              build.deletingLastPathComponent().lastPathComponent == "builds",
              root.lastPathComponent == ".runtime" else { throw VoiceFailure.packages }
        return root
    }

    static func installed() throws -> WorkerConfig {
        #if !arch(arm64)
        throw VoiceFailure.unsupported
        #else
        guard #available(macOS 26, *) else { throw VoiceFailure.unsupported }
        guard let resources = Bundle.main.resourceURL else { throw VoiceFailure.packages }
        let files = FileManager.default
        let id = Bundle.main.bundleIdentifier
        let root = try runtimeRoot(id: id, app: Bundle.main.bundleURL,
            support: files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
        if id == distributionID && !files.fileExists(atPath: root.path) {
            throw VoiceFailure.setup
        }
        let package = resources.appendingPathComponent("Qwen")
        let config = WorkerConfig(
            python: root.appendingPathComponent("venv/bin/python3.11"),
            script: package.appendingPathComponent("worker.py"),
            profile: package.appendingPathComponent("offline.sb"), root: root)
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
final class QwenVoice: SerenaEngine {
    private let makeConfig: () throws -> WorkerConfig
    private let checkAccess: @MainActor (WorkerConfig) async throws -> Void
    private let startup: Duration
    private let synthesis: Duration
    private let idle: Duration
    private var session: PipeSession?
    private var release: Task<Void, Never>?
    private var active: UUID?
    var onIdle: (() -> Void)?

    init() {
        makeConfig = WorkerConfig.installed
        checkAccess = { try await $0.checkAccess() }
        startup = .seconds(45)
        synthesis = .seconds(18)
        idle = .seconds(90)
    }

    #if MOCK_TESTS
    init(mock: WorkerConfig, startup: Duration = .seconds(3),
         synthesis: Duration = .seconds(2), idle: Duration = .seconds(5),
         checkAccess: @escaping @MainActor (WorkerConfig) async throws -> Void = { _ in }) {
        makeConfig = { mock }
        self.checkAccess = checkAccess
        self.startup = startup
        self.synthesis = synthesis
        self.idle = idle
    }
    var hasWorker: Bool { session != nil }
    private(set) var launchModes: [Bool] = []
    #endif

    static func preflight() -> VoiceFailure? {
        do { _ = try WorkerConfig.installed(); return nil }
        catch { return error as? VoiceFailure ?? .unavailable }
    }

    // Matches the worker's per-request Unicode code point limit.
    nonisolated private static let scalarLimit = 96

    nonisolated private static func safeContent(_ text: String) -> Bool {
        !text.isEmpty && !text.contains("<|") && !text.contains("|>") &&
            !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0)
                && $0 != "\n" && $0 != "\r" && $0 != "\t" }
    }

    nonisolated static func accepts(_ text: String) -> Bool {
        guard text.unicodeScalars.count <= scalarLimit, safeContent(text) else { return false }
        return text.contains { Language.forLetter($0) != nil || $0.isNumber }
    }

    // Check for unsafe markers before choosing cuts. A cut between '<' and '|'
    // must never make a previously rejected passage eligible. Check every
    // piece before queueing any part, including unusual graphemes and digits.
    nonisolated static func segments(_ text: String) -> [String] {
        guard safeContent(text) else { return [] }
        let pieces = text.voiceChunks(limit: scalarLimit)
        return pieces.allSatisfy(accepts) ? pieces : []
    }

    func preload() async throws {
        try await withSession(prewarm: true) { _ in () }
    }

    func render(_ text: String) async throws -> Data {
        guard Self.accepts(text) else { throw VoiceFailure.input }
        // An on-demand restart after idle should go straight to the real reply.
        return try await withSession(prewarm: false) { channel in
            try await channel.synthesize(text, timeout: synthesis)
        }
    }

    // Speaker holds eligible replies in its FIFO until preload completes. Only
    // one caller can own the handshake or the pipe, including across suspension.
    private func withSession<T>(
        prewarm: Bool, _ body: @MainActor (PipeSession) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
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
                session = nil
                let config = try makeConfig()
                try await checkAccess(config)
                try Task.checkCancellation()
                guard active == token else { throw CancellationError() }
                channel = try PipeSession(config, prewarm: prewarm)
                #if MOCK_TESTS
                launchModes.append(prewarm)
                #endif
                session = channel
                try await channel.handshake(timeout: startup)
            }
            try Task.checkCancellation()
            guard active == token else { throw CancellationError() }
            let result = try await body(channel)
            try Task.checkCancellation()
            guard active == token else { throw CancellationError() }
            release = Task { [weak self, idle] in
                do { try await Task.sleep(for: idle) } catch { return }
                guard let self, !Task.isCancelled, self.active == nil else { return }
                self.stop()
                self.onIdle?()
            }
            return result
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
