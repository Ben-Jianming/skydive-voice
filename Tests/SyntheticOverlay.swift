import AppKit
import CoreText

// In-memory white rounded labels on a transparent background. No SCStream,
// permission request, saved images or speech output are used in this test.
@main @MainActor
struct SyntheticOverlay {
    @MainActor private final class Frames { var values = [[LabelText]]() }

    static func bubble(_ text: String, x: Int, y: Int) -> [Bubble] {
        let scale = 2
        let width = 1100 * scale
        let height = 240 * scale
        let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        ctx.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let lines = text.components(separatedBy: "\n").map {
            CTLineCreateWithAttributedString(NSAttributedString(
                string: $0, attributes: [
                    .font: NSFont.systemFont(ofSize: 23, weight: .medium),
                    .foregroundColor: NSColor.black,
                ]))
        }
        let length = ceil(lines.map { CTLineGetTypographicBounds($0, nil, nil, nil) }.max()!) + 40
        let extra = (lines.count - 1) * 38
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.addPath(CGPath(roundedRect: CGRect(x: Double(x), y: Double(y), width: length, height: Double(56 + extra)),
                           cornerWidth: 24, cornerHeight: 24, transform: nil))
        ctx.fillPath()
        for (i, line) in lines.enumerated() {
            ctx.textPosition = CGPoint(x: x + 20, y: y + 20 + extra - i * 38)
            CTLineDraw(line, ctx)
        }
        return Bubble.scan(base: ctx.data!.assumingMemoryBound(to: UInt8.self),
                           width: width, height: height, stride: width * 4, scale: Double(scale))
    }

    static func main() async throws {
        try await verify(Trial.sentence)
        try await verify(Fixture.mixed)
        try await verify(Trial.bilingual)
        try verifyEdit()
    }

    static func verifyEdit() throws {
        let opening = [Fixture.start, Fixture.english]
        let old = opening + ["我们一起散步吧。"]
        let last = "我们现在出发吧。"
        let new = opening + [last]
        func scan(_ text: String, x: Int, y: Int) throws -> LabelText {
            let labels = bubble(text, x: x, y: y)
            guard labels.count == 1, let label = labels.first else { print("FAIL geometry"); exit(1) }
            let result = LabelText(text: try label.recognize(), x: label.x, y: label.y)
            guard result.key == LabelText.key(for: text) else {
                print("FAIL multiline OCR fixture", result.text)
                exit(1)
            }
            return result
        }
        let first = try scan(old.joined(separator: "\n"), x: 45, y: 20)
        let revised = try scan(new.joined(separator: "\n"), x: 58, y: 35)
        let split = try new.enumerated().map { try scan($0.element, x: 45, y: 155 - 65 * $0.offset) }
        for rows in [[revised], split] {
            for interval in [0.15, 1.5] {
                var tracker = ReplyTracker()
                tracker.update([first], window: 1, readInitial: true, at: 0)
                var items = tracker.takeReady(at: interval)
                tracker.update(rows, window: 1, readInitial: true, at: interval)
                items += tracker.takeReady(at: interval + 1)
                tracker.update([revised], window: 1, readInitial: true, at: interval + 2)
                items += tracker.takeReady(at: interval + 3)
                let expected = interval < 0.4 ? revised.key : first.key + LabelText.key(for: last)
                guard LabelText.key(for: items.map(\.text).joined()) == expected else {
                    print("FAIL repeated opening or stale tail")
                    exit(1)
                }
            }
        }
        print("PASS Vision three lines, final-line edits before/after delivery and split/merged layout")
    }

    static func verify(_ text: String) async throws {
        let full = bubble(text, x: 34, y: 158)
        let moved = bubble(text, x: 111, y: 67)
        let initial = text == Trial.bilingual ? "今天的风很轻，" : Fixture.start
        let prefix = bubble(initial, x: 511, y: 71)
        guard full.count == 1, moved.count == 1, prefix.count == 1 else {
            print("FAIL bubble segmentation")
            exit(1)
        }
        let log = Frames()
        var emitted = [Reply]()
        let buffer = ReplyBuffer { emitted += $0 }
        let reader = FrameReader(changing: {
            Task { @MainActor in buffer.changing(window: 7) }
        }, report: { labels, newerFrame in
            Task { @MainActor in
                log.values.append(labels)
                buffer.update(labels, window: 7, readInitial: false, newerFrame: newerFrame)
            }
        }, failed: { print("FAIL OCR"); exit(1) })
        defer { reader.stop() }
        func submit(_ bubbles: [Bubble]) async throws {
            let count = log.values.count
            let limit = ContinuousClock.now + .seconds(100)
            reader.submit(bubbles)
            while log.values.count == count && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(15))
            }
            guard log.values.count > count else { print("FAIL missing frame"); exit(1) }
        }
        try await submit([])
        try await submit(prefix)
        try await submit(full)
        try await submit(moved)
        reader.submit(moved)
        try await submit([])
        try await submit(full)
        try await Task.sleep(for: .seconds(1))
        let frames = log.values
        let received = LabelText.key(for: emitted.map(\.text).joined())
        let correct = LabelText.key(for: text)
        print("synthetic_ocr_frames=\(log.values.count) pieces=\(emitted.count) text_equals_fixture=\(received == correct)")
        guard log.values.count == 6, frames[1].first?.key == LabelText.key(for: initial),
              [2, 3, 5].allSatisfy({ frames[$0].first?.key == correct }), received == correct else {
            print("FAIL synthetic label recognition or speech ordering")
            exit(1)
        }
        let languages = emitted.flatMap { Passage.split($0.text).map(\.language) }
        let expected = Passage.split(text).map(\.language)
        guard languages == expected else { print("FAIL unexpected language order"); exit(1) }
        var queue = SpeechQueue()
        for reply in emitted {
            guard queue.append(reply.text, key: reply.key, edit: reply.edit, batch: UUID(), serena: true) else {
                print("FAIL unexpected rejection")
                exit(1)
            }
        }
        guard let clip = queue.next(), clip.system == nil, LabelText.key(for: clip.text) == correct else {
            print("FAIL expected a complete single-speaker request")
            exit(1)
        }
        queue.take(clip)
        guard queue.isEmpty else { print("FAIL second utterance"); exit(1) }
        print("PASS Vision, reflow, blank frame and reappearance, one Serena request", languages.map(\.rawValue))
    }
}
