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
            $0 == "--listen-system" || $0 == "--listen-serena" || $0 == "--listen-preloaded"
        }) {
            Task { await listen(serena: option != "--listen-system", waitForReady: option == "--listen-preloaded") }
            app.run()
            return
        }
        if let option = CommandLine.arguments.first(where: { $0 == "--check-qwen" || $0 == "--check-preload" }) {
            Task { await checkQwen(preload: option == "--check-preload") }
            app.run()
            return
        }
        let delegate = App()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }

    // Exercise the normal queue and output devices without ever constructing Reader.
    // No arguments, file inputs or pasteboard data can supply a different sentence.
    static func listen(serena: Bool, waitForReady: Bool) async {
        let speaker = Speaker()
        var finished = false
        var audio: Speaking?
        var failure: VoiceFailure?
        speaker.failure = { reason in
            failure = reason
            print("failure=\(reason.description)")
        }
        speaker.interruptedPlayback = {
            failure = .playback
            print("playback interrupted, no replay")
        }
        let enabled = ContinuousClock.now
        speaker.modelChanged = { state in
            print("model=\(state) since_enable=\(enabled.duration(to: .now))")
            fflush(nil)
        }
        speaker.setSerena(serena)
        if waitForReady {
            while speaker.modelState == .warming, ContinuousClock.now < enabled + .seconds(50) {
                try? await Task.sleep(for: .milliseconds(10))
            }
            guard speaker.modelState == .ready else {
                print("preload failed or deferred")
                speaker.stop()
                exit(1)
            }
        }
        let start = ContinuousClock.now
        print("request_after_enable=\(enabled.duration(to: start))")
        fflush(nil)
        speaker.missingVoice = { _ in print("system voice unavailable") }
        speaker.changed = { state in
            guard let state else { finished = true; return }
            if state == .serena || state == .system(.mandarin) {
                audio = state
                print("route=\(state.title) playback_start=\(start.duration(to: .now))")
                fflush(nil)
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
    static func checkQwen(preload: Bool) async {
        let engine = QwenVoice()
        let status: Int32
        do {
            if preload {
                let start = ContinuousClock.now
                try await engine.preload()
                print("preloaded=\(start.duration(to: .now))")
                fflush(nil)
            }
            for trial in 1...4 {
                let start = ContinuousClock.now
                let audio = try await engine.render(Trial.sentence)
                let elapsed = start.duration(to: .now)
                let decoded = try AVAudioPlayer(data: audio, fileTypeHint: AVFileType.wav.rawValue)
                guard decoded.duration > 0 else { throw VoiceFailure.audio }
                print("trial=\(trial) complete_wav=\(elapsed) audio_seconds=\(decoded.duration)")
                fflush(nil)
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
        window.title = Dashboard.title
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
        item.button?.toolTip = window.title + " — " + reader.state.rawValue
            + (reader.serena ? " · " + reader.modelState.title : "")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: reader.state.rawValue, action: nil, keyEquivalent: "")
        if reader.serena {
            menu.addItem(withTitle: reader.modelState.title, action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        func add(_ text: String, _ action: Selector) {
            menu.addItem(withTitle: text, action: action, keyEquivalent: "").target = self
        }
        add("显示 Skydive Voice", #selector(showWindow))
        add(reader.running ? "暂停读屏" : "开始读屏", #selector(toggle))
        if reader.canStop { add(reader.speaking == nil ? "停止预热" : "停止朗读", #selector(silence)) }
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
