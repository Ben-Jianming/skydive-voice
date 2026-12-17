import Darwin
import Foundation

// The only transport is two anonymous pipes inherited by the sandboxed process.
// One request at a time. Reads are bounded and yield so that Stop stays responsive.
@MainActor
final class PipeSession {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var closed = false
    var running: Bool { !closed && process.isRunning }

    init(_ config: WorkerConfig, prewarm: Bool = false) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = [
            "-f", config.profile.path, config.python.path, "-I", "-S", "-B", "-u",
            config.script.path, config.root.path,
        ] + (prewarm ? ["--prewarm"] : [])
        process.currentDirectoryURL = config.root
        process.environment = [
            "PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8",
            "HOME": config.root.path, "HF_HOME": config.root.appendingPathComponent("offline").path,
            "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1", "HF_HUB_DISABLE_IMPLICIT_TOKEN": "1",
            "HF_HUB_DISABLE_XET": "1", "DO_NOT_TRACK": "1", "TOKENIZERS_PARALLELISM": "false",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let writer = input.fileHandleForWriting.fileDescriptor
        let reader = output.fileHandleForReading.fileDescriptor
        // Do not change the signal disposition for the rest of the application.
        guard fcntl(writer, F_SETNOSIGPIPE, 1) != -1,
              fcntl(writer, F_SETFL, O_NONBLOCK) != -1,
              fcntl(reader, F_SETFL, O_NONBLOCK) != -1 else { throw VoiceFailure.unavailable }
        do { try process.run() } catch { throw VoiceFailure.isolation }
    }

    func handshake(timeout: Duration) async throws {
        let data = try await read(4, until: .now + timeout)
        switch String(decoding: data, as: UTF8.self) {
        case "SV01": return
        case "FILE": throw VoiceFailure.model
        case "DEPS": throw VoiceFailure.packages
        case "SAFE": throw VoiceFailure.isolation
        case "FAIL": throw VoiceFailure.unavailable
        default: throw VoiceFailure.protocolError
        }
    }

    func synthesize(_ text: String, timeout: Duration) async throws -> Data {
        let bytes = Data(text.utf8)
        guard !bytes.isEmpty, bytes.count <= 384, running else { throw VoiceFailure.unavailable }
        var length = UInt32(bytes.count).bigEndian
        var frame = withUnsafeBytes(of: &length) { Data($0) }
        frame.append(bytes)
        let deadline = ContinuousClock.now + timeout
        // A single frame is smaller than PIPE_BUF. Never retry a partial write.
        let fd = input.fileHandleForWriting.fileDescriptor
        let sent = frame.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard sent == frame.count else { throw VoiceFailure.unavailable }
        let header = try await read(4, until: deadline)
        let size = header.reduce(0) { ($0 << 8) | Int($1) }
        guard size != 0 else { throw VoiceFailure.unavailable }
        guard VoiceWAV.range.contains(size) else { throw VoiceFailure.protocolError }
        let data = try await read(size, until: deadline)
        try VoiceWAV.validate(data)
        return data
    }

    private func read(_ count: Int, until deadline: ContinuousClock.Instant) async throws -> Data {
        var result = Data()
        result.reserveCapacity(count)
        var buffer = [UInt8](repeating: 0, count: min(65_536, count))
        while result.count < count {
            try Task.checkCancellation()
            guard !closed else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw VoiceFailure.timeout }
            let remaining = min(buffer.count, count - result.count)
            let n = Darwin.read(output.fileHandleForReading.fileDescriptor, &buffer, remaining)
            if n > 0 {
                result.append(buffer, count: n)
            } else if n < 0 && (errno == EAGAIN || errno == EINTR) {
                try await Task.sleep(for: .milliseconds(6))
            } else {
                throw VoiceFailure.protocolError
            }
        }
        return result
    }

    func close() {
        guard !closed else { return }
        closed = true
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        // This worker has no files to flush. Do not wait on the UI thread for inference.
        if process.isRunning { process.terminate() }
    }
}

enum VoiceWAV {
    // The worker writes the canonical 44-byte PCM header, no other RIFF chunks.
    static let range = (44 + 2 * 1200)...(44 + 2 * 24_000 * 45)

    static func validate(_ data: Data) throws {
        func word(_ i: Int) -> Int { Int(data[i]) | Int(data[i + 1]) << 8 }
        func dword(_ i: Int) -> Int { word(i) | word(i + 2) << 16 }
        guard data.startIndex == 0, range.contains(data.count), data.count.isMultiple(of: 2),
              data.prefix(4) == Data("RIFF".utf8), dword(4) == data.count - 8,
              data[8..<16] == Data("WAVEfmt ".utf8), dword(16) == 16,
              word(20) == 1, word(22) == 1, dword(24) == 24_000, dword(28) == 48_000,
              word(32) == 2, word(34) == 16, data[36..<40] == Data("data".utf8),
              dword(40) == data.count - 44, data.dropFirst(44).contains(where: { $0 != 0 })
        else { throw VoiceFailure.audio }
    }
}
