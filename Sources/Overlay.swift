import AppKit
import ScreenCaptureKit

enum Overlay {
    static let bundleID = "com.openai.sky.dive"
    static func matches(owner: String?, title: String?, layer: Int, size: CGSize) -> Bool {
        // On this release, the reply canvas is a large untitled floating
        // window. Never fall back to capturing a display or the composer.
        owner == bundleID && (title ?? "").isEmpty && layer == 102 && size.width >= 320 && size.height >= 240
    }

    static func windows() async throws -> [SCWindow] {
        let list = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        return list.windows.filter {
            matches(
                owner: $0.owningApplication?.bundleIdentifier, title: $0.title,
                layer: $0.windowLayer, size: $0.frame.size)
        }
    }

    static func config(for window: SCWindow, scale: Double) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = Int(window.frame.width * scale)
        c.height = Int(window.frame.height * scale)
        c.pixelFormat = kCVPixelFormatType_32BGRA
        c.shouldBeOpaque = false
        c.backgroundColor = CGColor.clear
        c.showsCursor = false
        c.ignoreShadowsSingleWindow = true
        c.capturesAudio = false
        c.minimumFrameInterval = CMTime(value: 1, timescale: 4)
        c.queueDepth = 3
        return c
    }
}
