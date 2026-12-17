import AVFoundation
import AppKit
import SwiftUI

@main
@MainActor
final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let reader = Reader()
    var window: NSWindow!
    var item: NSStatusItem!

    static func main() {
        let app = NSApplication.shared
        if let option = CommandLine.arguments.dropFirst().first(where: {
            $0 == "--listen-system" || $0 == "--listen-serena"
        }) {
            Task { await listen(serena: option == "--listen-serena") }
            app.run()
            return
        }
        if CommandLine.arguments.contains("--check-qwen") {
            Task { await checkQwen() }
            app.run()
            return
        }
        let delegate = App()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    // Exercise the normal queue and output devices without ever constructing Reader.
    // No arguments, file inputs or pasteboard data can supply a different sentence.
    static func listen(serena: Bool) async {
        let speaker = Speaker()
        speaker.setSerena(serena)
        let start = ContinuousClock.now
        var finished = false
        var audio: Speaking?
        var failure: VoiceFailure?
        speaker.fallback = { reason in
            failure = reason
            print("fallback=\(reason.description)")
        }
        speaker.missingVoice = { _ in print("system voice unavailable") }
        speaker.changed = { state in
            guard let state else { finished = true; return }
            if state != .requesting {
                audio = state
                print("route=\(state.title) ready=\(start.duration(to: .now))")
            }
        }
        speaker.read([Trial.sentence])
        while !finished, ContinuousClock.now < start + .seconds(120) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        let success = finished && audio == (serena ? .serena : .system(.mandarin)) && failure == nil
        print("finished=\(finished) elapsed=\(start.duration(to: .now))")
        speaker.stop()
        exit(success ? 0 : 1)
    }

    // This path never constructs Reader, requests capture access or plays speech.
    static func checkQwen() async {
        let engine = QwenVoice()
        let status: Int32
        do {
            for trial in 1...4 {
                let start = ContinuousClock.now
                let audio = try await engine.render(Trial.sentence)
                let elapsed = start.duration(to: .now)
                let decoded = try AVAudioPlayer(data: audio, fileTypeHint: AVFileType.wav.rawValue)
                guard decoded.duration > 0 else { throw VoiceFailure.audio }
                print("trial=\(trial) complete_wav=\(elapsed) audio_seconds=\(decoded.duration)")
            }
            status = 0
        } catch {
            print("check failed: \((error as? VoiceFailure ?? .unavailable).description)")
            status = 1
        }
        engine.stop()
        exit(status)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let dashboard = Dashboard(reader: reader) { [weak self] in self?.window.orderOut(nil) }
        let host = NSHostingController(rootView: dashboard)
        host.sizingOptions = [.preferredContentSize, .minSize, .maxSize]
        window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.title = "Skydive Voice"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.setContentSize(host.view.fittingSize)
        window.center()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.menu = NSMenu()
        item.menu?.delegate = self
        reader.onChange = { [weak self] in self?.refreshIcon() }
        // A new build starts paused. Testing the voice never needs capture permission.
        reader.stop()
        showWindow()
    }

    func refreshIcon() {
        let name =
            reader.speaking != nil ? "speaker.wave.2.fill" : (reader.running ? "waveform" : "pause.circle")
        item.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: "Skydive Voice")
        item.button?.toolTip = "Skydive Voice — " + reader.state.rawValue
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: reader.state.rawValue, action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        func add(_ text: String, _ action: Selector) {
            menu.addItem(withTitle: text, action: action, keyEquivalent: "").target = self
        }
        add("显示 Skydive Voice", #selector(showWindow))
        add(reader.running ? "暂停读屏" : "开始读屏", #selector(toggle))
        if reader.speaking != nil { add("停止朗读", #selector(silence)) }
        menu.addItem(.separator())
        add("退出 Skydive Voice", #selector(quit))
    }
    @objc func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    @objc func toggle() {
        if reader.running {
            reader.stop()
        } else {
            reader.start()
            if !reader.running { showWindow() }
        }
    }
    @objc func silence() { reader.silence() }
    @objc func quit() { NSApp.terminate(nil) }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) { reader.stop() }
}
