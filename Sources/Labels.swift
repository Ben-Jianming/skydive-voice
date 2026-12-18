import CoreText
import CoreVideo
import Foundation
import Vision

struct Bubble: Equatable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
    var pixels: Data

    // Detect separate opaque runs against the transparent overlay. Coordinates
    // are measured in pixels from top left, as supplied by ScreenCaptureKit.
    static func extract(_ pixelBuffer: CVPixelBuffer, scale: Double) -> [Bubble] {
        guard CVPixelBufferGetPixelFormatType(pixelBuffer) == kCVPixelFormatType_32BGRA,
            CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly) == kCVReturnSuccess
        else { return [] }
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return [] }
        return scan(
            base: base.assumingMemoryBound(to: UInt8.self),
            width: CVPixelBufferGetWidth(pixelBuffer), height: CVPixelBufferGetHeight(pixelBuffer),
            stride: CVPixelBufferGetBytesPerRow(pixelBuffer), scale: scale)
    }

    private struct Box {
        var left, right, top, bottom: Int
        var firstWidth: Int
        var lastWidth: Int
    }

    static func scan(base: UnsafePointer<UInt8>, width: Int, height: Int, stride: Int, scale: Double)
        -> [Bubble]
    {
        var open = [Box]()
        var complete = [Box]()
        let minimum = max(6, Int(8 * scale))
        for y in 0..<height {
            let row = base.advanced(by: y * stride)
            var x = 0
            var next = [Box]()
            while x < width {
                // Stride through transparent spans, then refine the edge.
                while x < width && row[4 * x + 3] < 220 { x += 4 }
                if x >= width { break }
                var left = x
                while left > 0 && row[4 * (left - 1) + 3] >= 220 { left -= 1 }
                while x < width && row[4 * x + 3] >= 220 { x += 1 }
                let length = x - left
                if length < minimum { continue }
                if let i = open.firstIndex(where: { $0.left < x && $0.right > left }) {
                    var b = open.remove(at: i)
                    b.left = min(b.left, left)
                    b.right = max(b.right, x)
                    b.bottom = y + 1
                    b.lastWidth = length
                    next.append(b)
                } else {
                    next.append(
                        Box(
                            left: left, right: x, top: y, bottom: y + 1,
                            firstWidth: length, lastWidth: length))
                }
            }
            complete += open
            open = next
        }
        complete += open
        var labels = [Bubble]()
        for b in complete {
            let w = b.right - b.left
            let h = b.bottom - b.top
            guard Double(w) >= 24 * scale, Double(h) >= 18 * scale, Double(h) <= 420 * scale,
                w > b.firstWidth + 3 || w > b.lastWidth + 3
            else { continue }
            // Keep monochrome ink on light, rounded label backgrounds. Remove
            // shadow and transparency so Vision sees a clean white margin.
            var pixels = Data(count: w * h)
            var paper = 0
            var ink = 0
            pixels.withUnsafeMutableBytes { raw in
                let out = raw.bindMemory(to: UInt8.self)
                for y in 0..<h {
                    let row = base.advanced(by: (y + b.top) * stride + b.left * 4)
                    for x in 0..<w {
                        let p = row.advanced(by: 4 * x)
                        let gray = p[3] < 220 ? 255 : (Int(p[0]) + 2 * Int(p[1]) + Int(p[2])) / 4
                        if gray >= 220 && p[3] >= 220 { paper += 1 }
                        if gray < 140 { ink += 1 }
                        out[y * w + x] = UInt8(gray)
                    }
                }
            }
            guard paper > w * h / 2, ink >= 5 else { continue }
            labels.append(Bubble(x: b.left, y: b.top, width: w, height: h, pixels: pixels))
        }
        // Each vertical stack is read top-to-bottom, then the next stack.
        labels.sort { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        var ordered = [Bubble]()
        while let first = labels.first {
            let end = labels.firstIndex { Double($0.x - first.x) > 14 * scale } ?? labels.endIndex
            ordered += labels[..<end].sorted { $0.y < $1.y }
            labels.removeFirst(end)
        }
        return ordered
    }

    // Ask Vision to prepare its language models before the first live
    // reply arrives, even when the initial overlay contains no text.
    static let warmUp: Void = {
        let width = 200
        let height = 44
        guard
            let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0),
            let data = ctx.data
        else { return }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let font = CTFontCreateWithName("Helvetica" as CFString, 20, nil)
        let text = NSAttributedString(
            string: "Hello 中文",
            attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font
            ])
        ctx.textPosition = CGPoint(x: 16, y: 14)
        CTLineDraw(CTLineCreateWithAttributedString(text), ctx)
        let warm = Bubble(
            x: 0, y: 0, width: width, height: height, pixels: Data(bytes: data, count: width * height))
        _ = try? warm.recognize()
    }()

    func recognize() throws -> String {
        let provider = CGDataProvider(data: pixels as CFData)!
        let gray = CGColorSpaceCreateDeviceGray()
        guard
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                bytesPerRow: width, space: gray, bitmapInfo: [], provider: provider,
                decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { return "" }
        let factor = height < 66 ? 2 : 1
        let w = width * factor
        let h = height * factor
        guard
            let context = CGContext(
                data: nil, width: w + 24, height: h + 24, bitsPerComponent: 8,
                bytesPerRow: 0, space: gray, bitmapInfo: 0)
        else { return "" }
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: w + 24, height: h + 24))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 12, y: 12, width: w, height: h))
        guard let prepared = context.makeImage() else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US", "zh-Hant"]
        request.usesLanguageCorrection = true
        try VNImageRequestHandler(cgImage: prepared).perform([request])
        return (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first?.string
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
