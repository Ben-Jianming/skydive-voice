import AppKit
import ScreenCaptureKit

// Coalesce changing frames separately from Vision work. While recognition is
// busy, retain only the latest pending snapshot, never a queue of screenshots.
// Only submit/stop cross queues. The serial work queue owns the OCR cache
// and warm-up flag. Reply tracking is shared across feeds on the main actor.
// Callbacks are immutable and must themselves be safe to send.
final class FrameReader: @unchecked Sendable {
    private let queue = DispatchQueue(label: "reader.frames.pending", qos: .userInitiated)
    private let work = DispatchQueue(label: "reader.ocr", qos: .userInitiated)
    private var busy = false
    private var waiting = false
    private var changedAt: TimeInterval?
    private var first = true
    private var needsWarmUp = true
    private var lastFrame: [Bubble]?
    private var cache: [(Bubble, String)] = []
    private var pending: DispatchWorkItem?
    private let changing: @Sendable () -> Void
    private let report: @Sendable ([LabelText], Bool) -> Void
    private let failed: @Sendable () -> Void
    private var stopped = false

    init(changing: @escaping @Sendable () -> Void,
         report: @escaping @Sendable ([LabelText], Bool) -> Void,
         failed: @escaping @Sendable () -> Void) {
        self.changing = changing
        self.report = report
        self.failed = failed
    }

    func submit(_ bubbles: [Bubble]) {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.lastFrame != bubbles else { return }
            self.lastFrame = bubbles
            self.changing()
            self.pending?.cancel()
            if self.first {
                // Establish the baseline immediately, before an incoming reply
                // can be folded into the initial set of already-visible labels.
                self.first = false
                self.schedule()
                return
            }
            let now = ProcessInfo.processInfo.systemUptime
            let start = self.changedAt ?? now
            self.changedAt = start
            self.waiting = false
            let item = DispatchWorkItem { [weak self] in self?.schedule() }
            self.pending = item
            let delay = max(0, min(0.28, start + 0.7 - now))
            self.queue.asyncAfter(deadline: .now() + delay, execute: item)
        }
    }

    private func schedule() {
        dispatchPrecondition(condition: .onQueue(queue))
        guard !stopped, let bubbles = lastFrame else { return }
        pending = nil
        changedAt = nil
        if busy {
            waiting = true
            return
        }
        waiting = false
        busy = true
        work.async { [weak self] in
            guard let self else { return }
            self.recognize(bubbles)
            self.queue.async {
                self.busy = false
                if self.waiting { self.schedule() }
            }
        }
    }

    private func recognize(_ bubbles: [Bubble]) {
        dispatchPrecondition(condition: .onQueue(work))
        do {
            if needsWarmUp && bubbles.isEmpty { _ = Bubble.warmUp }
            needsWarmUp = false
            let results = try bubbles.map { b -> (Bubble, String) in
                if let match = cache.first(where: { $0.0.width == b.width && $0.0.pixels == b.pixels }) {
                    return (b, match.1)
                }
                return (b, try b.recognize())
            }
            cache = results
            let labels = results.map { LabelText(text: $0.1, x: $0.0.x, y: $0.0.y) }.filter {
                !$0.key.isEmpty
            }
            queue.async { [weak self] in
                guard let self, !self.stopped else { return }
                self.report(labels, self.lastFrame != bubbles)
            }
        } catch {
            failed()
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopped = true
            self?.pending?.cancel()
            self?.work.async { [weak self] in self?.cache = [] }
            self?.lastFrame = nil
        }
    }
}

final class WindowFeed: NSObject, SCStreamOutput, SCStreamDelegate {
    let delivery = DispatchQueue(label: "reader.frames", qos: .utility)
    let reader: FrameReader
    let streamScale: Double
    var stream: SCStream!
    let onEnd: (Error) -> Void
    let frame: CGRect

    init(window: SCWindow, reader: FrameReader, onEnd: @escaping (Error) -> Void) throws {
        self.reader = reader
        self.onEnd = onEnd
        frame = window.frame
        let filter = SCContentFilter(desktopIndependentWindow: window)
        streamScale = min(2, Double(filter.pointPixelScale))
        super.init()
        stream = SCStream(
            filter: filter, configuration: Overlay.config(for: window, scale: streamScale),
            delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: delivery)
    }
    func stream(
        _ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .screen, sampleBuffer.isValid,
            let info =
                (CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]])?.first,
            let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw)
        else { return }
        if status == .blank || status == .suspended {
            reader.submit([])
            return
        }
        guard status == .complete, let buffer = sampleBuffer.imageBuffer else { return }
        reader.submit(Bubble.extract(buffer, scale: streamScale))
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { onEnd(error) }
    func stop() {
        reader.stop()
        stream.stopCapture { _ in }
    }
}
