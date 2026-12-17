import AppKit
import ScreenCaptureKit
import SwiftUI

@MainActor
final class Reader: ObservableObject {
    enum State: String {
        case waiting = "等待 Skydive"
        case starting = "正在准备文字识别"
        case ready = "正在等待新回复"
        case paused = "已暂停读屏"
        case permission = "需要录屏权限"
        case interrupted = "已停止捕获"
        case error = "无法读取 Skydive"
    }

    @Published var state: State = .waiting
    @Published var speaking: Speaking?
    @Published private(set) var serena = false
    @Published private(set) var modelState: SerenaState = .released
    @Published private(set) var voiceIssue: String?
    @Published var speed: Double = 1 { didSet { speaker.speed = speed } }
    @Published var missing: Language?
    var onChange: (() -> Void)?
    var running: Bool { watcher != nil }
    var canStop: Bool { speaking != nil || modelState == .warming }
    private let speaker = Speaker()
    private var watcher: Task<Void, Never>?
    private var feeds = [CGWindowID: WindowFeed]()
    private var tokens = [CGWindowID: UUID]()
    private var session = UUID()
    private var initial = true
    private var previousIDs = Set<CGWindowID>()

    init() {
        speaker.modelChanged = { [weak self] state in
            self?.modelState = state
            self?.onChange?()
        }
        speaker.fallback = { [weak self] reason in
            self?.serena = false
            self?.voiceIssue = reason.description + "，已切回 macOS 语音。"
            self?.onChange?()
        }
        speaker.changed = { [weak self] lang in
            self?.speaking = lang
            self?.onChange?()
        }
        speaker.missingVoice = { [weak self] lang in self?.missing = lang }
    }

    func setSerena(_ enabled: Bool) {
        voiceIssue = nil
        if enabled, let issue = QwenVoice.preflight() {
            voiceIssue = issue.description + "，继续使用 macOS 语音。"
            return
        }
        speaker.setSerena(enabled)
        serena = enabled
        onChange?()
    }

    func preview() {
        guard !CommandLine.arguments.contains("--silent"), speaking == nil else { return }
        missing = nil
        speaker.read([Trial.sentence])
    }

    func start() {
        guard watcher == nil else { return }
        guard CGPreflightScreenCaptureAccess() else {
            state = .permission
            onChange?()
            return
        }
        speaker.prepareSerena()
        initial = true
        previousIDs.removeAll()
        state = .waiting
        let current = UUID()
        session = current
        watcher = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh(current)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        onChange?()
    }

    func silence() { speaker.stop() }

    func stop(_ reason: State = .paused) {
        session = UUID()
        watcher?.cancel()
        watcher = nil
        tokens.removeAll()
        for f in feeds.values { f.stop() }
        feeds.removeAll()
        state = reason
        silence()
        onChange?()
    }

    private func refresh(_ current: UUID) async {
        guard session == current else { return }
        do {
            let launched = !NSRunningApplication.runningApplications(withBundleIdentifier: Overlay.bundleID)
                .isEmpty
            let windows = launched ? try await Overlay.windows() : []
            guard session == current else { return }
            for (id, feed) in feeds
            where !windows.contains(where: { $0.windowID == id && $0.frame.size == feed.frame.size }) {
                tokens[id] = nil
                feeds[id] = nil
                feed.stop()
            }
            if windows.isEmpty {
                if state != .waiting { silence() }
                state = .waiting
            }
            for window in windows where feeds[window.windowID] == nil {
                let id = window.windowID
                let token = UUID()
                tokens[id] = token
                state = .starting
                let reader = FrameReader(
                    readInitial: !initial && !previousIDs.contains(id),
                    report: { [weak self] replies, _ in
                        Task { @MainActor in
                            guard let self, self.tokens[id] == token else { return }
                            self.state = .ready
                            if !replies.isEmpty && !CommandLine.arguments.contains("--silent") {
                                self.speaker.read(replies)
                            }
                            self.onChange?()
                        }
                    },
                    failed: { [weak self] in
                        Task { @MainActor in
                            guard let self, self.tokens[id] == token else { return }
                            self.stop(.error)
                        }
                    })
                let feed = try WindowFeed(
                    window: window, reader: reader,
                    onEnd: { [weak self] error in
                        Task { @MainActor in
                            guard let self, self.tokens[id] == token else { return }
                            if (error as NSError).code == SCStreamError.Code.noCaptureSource.rawValue
                                || NSRunningApplication.runningApplications(
                                    withBundleIdentifier: Overlay.bundleID
                                ).isEmpty
                            {
                                self.tokens[id] = nil
                                self.feeds[id] = nil
                                self.silence()
                                self.state = .waiting
                                self.onChange?()
                            } else {
                                self.stop(.interrupted)
                            }
                        }
                    })
                previousIDs.insert(id)
                feeds[id] = feed
                try await feed.stream.startCapture()
                guard session == current else {
                    feed.stop()
                    return
                }
            }
            initial = false
            onChange?()
        } catch {
            if session == current { stop(CGPreflightScreenCaptureAccess() ? .error : .permission) }
        }
    }
}
