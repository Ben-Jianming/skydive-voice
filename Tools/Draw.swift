import AppKit
import SwiftUI

@main struct Draw {
    @MainActor static func main() throws {
        _ = NSApplication.shared
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for size in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let renderer = ImageRenderer(content: Mark().padding(5))
                renderer.scale = Double(size * scale) / 66
                let bitmap = NSBitmapImageRep(cgImage: renderer.cgImage!)
                let path = dir.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: path)
            }
        }
    }
}
