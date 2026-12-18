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
        case legacy = "请先暂停旧版读屏"
        case busy = "另一份 Skydive Voice 正在读屏"
        case lockError = "无法确认读屏是否空闲"
        case interrupted = "已停止捕获"
        case error = "无法读取 Skydive"
    }

    @Published var state: State = .waiting
    @Published var speaking: Speaking?
    @Published private(set) var serena = false
    @Published private(set) var modelState: SerenaState = .released
    @Published private(set) var voiceIssue: String?
    @Published private(set) var legacyNames = ""
    @Published var speed: Double = 1 { didSet { speaker.speed = speed } }
    @Published var missing: Language?
    var onChange: (() -> Void)?
    var running: Bool { watcher != nil }
    var canStop: Bool { speaking != nil || modelState == .warming || modelState == .failed }
    private let speaker = Speaker()
    private lazy var replies = ReplyBuffer { [weak self] items in
        guard let self, self.running, !CommandLine.arguments.contains("--silent") else { return }
        self.speaker.readReplies(items)
    }
    private var lease: ReaderLease?
    private var legacy = LegacyReaders()
    private var watcher: Task<Void, Never>?
    private var feeds = [CGWindowID: WindowFeed]()
    private var tokens = [CGWindowID: UUID]()
    private var session = UUID()
    private var initial = true

    init() {
        speaker.modelChanged = { [weak self] state in
            self?.modelState = state
            self?.onChange?()
        }
        speaker.failure = { [weak self] reason in
            self?.voiceIssue = reason.description + (reason == .input ? "，已跳过。" : "，可重试或改用系统语音。")
            self?.onChange?()
        }
        speaker.interruptedPlayback = { [weak self] in
            self?.voiceIssue = "播放中断，已跳过当前片段以免重读。"
            self?.onChange?()
        }
        speaker.changed = { [weak self] lang in
            if lang == .serena, self?.modelState != .failed { self?.voiceIssue = nil }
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
        if serena != enabled { replies.clear() }
        speaker.setSerena(enabled)
        serena = enabled
        onChange?()
    }

    func preview() {
        guard !CommandLine.arguments.contains("--silent"), speaking == nil, modelState != .failed else { return }
        missing = nil
        speaker.read([serena ? Trial.bilingual : Trial.sentence])
    }

    func retrySerena() {
        guard modelState == .failed else { return }
        voiceIssue = nil
        speaker.retrySerena()
    }

    func useSystemForWaiting() {
        guard modelState == .failed else { return }
        voiceIssue = nil
        serena = false
        speaker.useSystemForWaiting()
        onChange?()
    }

    func start(acknowledgeLegacy: Bool = false) {
        guard watcher == nil else { return }
        if let names = legacy.check(LegacyReaders.running(),
                                    acknowledge: acknowledgeLegacy && state == .legacy) {
            legacyNames = names
            state = .legacy
            onChange?()
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            state = .permission
            onChange?()
            return
        }
        do { lease = try ReaderLease() }
        catch {
            state = (error as? ReaderLease.Failure) == .busy ? .busy : .lockError
            onChange?()
            return
        }
        speaker.prepareSerena()
        initial = true
        replies.clear(reset: true)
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

    func silence() {
        replies.clear()
        voiceIssue = nil
        speaker.stop()
    }

    func stop(_ reason: State = .paused) {
        session = UUID()
        watcher?.cancel()
        watcher = nil
        tokens.removeAll()
        for f in feeds.values { f.stop() }
        feeds.removeAll()
        state = reason
        voiceIssue = nil
        replies.clear(reset: true)
        speaker.stop()
        lease = nil
        if reason != .legacy { legacy = LegacyReaders() }
        onChange?()
    }

    private func refresh(_ current: UUID) async {
        guard session == current else { return }
        if let names = legacy.check(LegacyReaders.running()) {
            legacyNames = names
            stop(.legacy)
            return
        }
        do {
            let launched = !NSRunningApplication.runningApplications(withBundleIdentifier: Overlay.bundleID)
                .isEmpty
            let windows = launched ? try await Overlay.windows() : []
            guard session == current else { return }
            for (id, feed) in feeds
            where !windows.contains(where: { $0.windowID == id && $0.frame.size == feed.frame.size }) {
                tokens[id] = nil
                feeds[id] = nil
                replies.remove(window: id)
                feed.stop()
            }
            if windows.isEmpty {
                // An overlay can be replaced while a reply is playing. Losing
                // the canvas alone must not cancel and restart the same voice.
                if !launched && state != .waiting { silence() }
                state = .waiting
            }
            for window in windows where feeds[window.windowID] == nil {
                let id = window.windowID
                let token = UUID()
                tokens[id] = token
                state = .starting
                let readInitial = !initial
                let reader = FrameReader(
                    changing: { [weak self] in
                        Task { @MainActor in
                            guard let self, self.tokens[id] == token else { return }
                            self.replies.changing(window: id)
                        }
                    },
                    report: { [weak self] labels, newerFrame in
                        Task { @MainActor in
                            guard let self, self.tokens[id] == token else { return }
                            self.state = .ready
                            self.replies.update(labels, window: id, readInitial: readInitial,
                                                newerFrame: newerFrame)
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
                            let closed = NSRunningApplication.runningApplications(
                                withBundleIdentifier: Overlay.bundleID).isEmpty
                            if (error as NSError).code == SCStreamError.Code.noCaptureSource.rawValue || closed {
                                self.tokens[id] = nil
                                self.feeds[id] = nil
                                self.replies.remove(window: id)
                                if closed { self.silence() }
                                if self.feeds.isEmpty { self.state = .waiting }
                                self.onChange?()
                            } else {
                                self.stop(.interrupted)
                            }
                        }
                    })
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
