import Foundation

// One continuous model waveform, no artificial join positions. Reject
// silence or an excessively clipped test fixture without using a speaker.
enum AudioMetrics {
    static func check(_ data: Data) throws {
        try VoiceWAV.validate(data)
        let frames = (data.count - 44) / 2
        var active = 0, clipped = 0
        data.withUnsafeBytes { raw in
            for frame in 0..<frames {
                let word = raw.loadUnaligned(fromByteOffset: 44 + 2 * frame, as: Int16.self)
                let level = abs(Int(Int16(littleEndian: word)))
                if level > 131 { active += 1 }
                if level >= 32767 { clipped += 1 }
            }
        }
        guard frames >= 12_000, active > frames / 20, clipped < frames / 100 else {
            throw VoiceFailure.audio
        }
    }
}
