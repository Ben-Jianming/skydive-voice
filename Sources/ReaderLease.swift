import AppKit
import Darwin

// App identifiers differ between the project and the downloadable app.
// Only an active capture session holds a lock. It contains no PID or text,
// survives a stale empty file, and is released by macOS even after a crash.
final class ReaderLease {
    enum Failure: Error { case busy, unavailable }
    private let descriptor: Int32

    init(directory: URL = FileManager.default.temporaryDirectory) throws {
        let file = directory.appendingPathComponent("io.github.ben-jianming.SkydiveVoice.reader.lock")
        let flags = O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK
        let fd = Darwin.open(file.path, flags, 0o600)
        guard fd >= 0 else { throw errno == EWOULDBLOCK ? Failure.busy : Failure.unavailable }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1 else {
            Darwin.close(fd)
            throw Failure.unavailable
        }
        descriptor = fd
    }

    deinit { Darwin.close(descriptor) }
}

// Older versions cannot participate in the lock. Their pause switch is
// private. Ask the user once per session, without requiring Accessibility
// access, activating a window, or stopping a different process.
struct LegacyReaders {
    private static let titles = [
        "local.skydive-reader.mac": "Reader",
        "local.skydive-reader.local": "Reader Local",
        "local.skydive-reader.mixed": "Reader Mixed",
        "local.skydive-voice.preview": "Voice 预览版",
        "local.skydive-voice.preview.v02": "Voice 项目版",
        WorkerConfig.distributionID: "Voice 安装版",
    ]
    private var confirmed = Set<pid_t>()
    private var waiting = Set<pid_t>()

    static func running() -> [pid_t: String] {
        var result = [pid_t: String]()
        for (identifier, title) in titles {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                where !app.isTerminated && app.processIdentifier != getpid() {
                if identifier == WorkerConfig.distributionID, let url = app.bundleURL,
                   Bundle(url: url)?.object(forInfoDictionaryKey: "SkydiveVoiceReaderLease") as? Bool == true {
                    continue
                }
                result[app.processIdentifier] = title
            }
        }
        return result
    }

    mutating func check(_ running: [pid_t: String], acknowledge: Bool = false) -> String? {
        let live = Set(running.keys)
        confirmed.formIntersection(live)
        if acknowledge { confirmed.formUnion(waiting.intersection(live)) }
        waiting = live.subtracting(confirmed)
        guard !waiting.isEmpty else { return nil }
        return Set(waiting.compactMap { running[$0] }).sorted().joined(separator: "、")
    }
}
