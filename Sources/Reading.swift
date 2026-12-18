import Foundation

enum Language: String, Equatable {
    case mandarin = "zh-CN"
    case english = "en-US"

    static func forLetter(_ ch: Character) -> Language? {
        guard let first = ch.unicodeScalars.first else { return nil }
        switch first.value {
        case 0x3400...0x4dbf, 0x4e00...0x9fff, 0xf900...0xfaff, 0x20000...0x323af, 0x3007:
            return .mandarin
        case 65...90, 97...122, 0xc0...0x24f, 0x1e00...0x1eff, 0xff21...0xff3a, 0xff41...0xff5a:
            return ch.isLetter ? .english : nil
        default: return nil
        }
    }
}

struct Passage: Equatable {
    let language: Language
    let text: String

    // Keep offsets in Characters so combining marks and emoji stay intact.
    static func split(_ text: String) -> [Passage] {
        var current: Language?
        var result = [Passage]()
        var buffer = ""
        var pending = ""
        func flush() {
            guard let language = current else { return }
            let words = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty { result.append(Passage(language: language, text: words)) }
        }
        for ch in text {
            guard let next = Language.forLetter(ch) else {
                pending.append(ch)
                continue
            }
            if let current, current != next {
                // A number right before a unit belongs to that unit when separated by spaces.
                let prefix = pending.lastIndex(where: { !$0.isNumber && !$0.isWhitespace && $0 != "." })
                let start = prefix.map { pending.index(after: $0) } ?? pending.startIndex
                let tail = pending[start...]
                if tail.contains(where: \.isNumber), tail.first?.isWhitespace == true,
                    tail.last?.isNumber == true
                {
                    buffer += String(pending[..<start])
                    pending = String(tail)
                } else {
                    buffer += pending
                    pending = ""
                }
                flush()
                buffer = ""
            }
            current = next
            buffer += pending
            pending = ""
            buffer.append(ch)
        }
        if current == nil && pending.contains(where: \.isNumber) { current = .english }
        buffer += pending
        flush()
        return result
    }
}

extension String {
    // Split only an oversized utterance. Count Unicode scalars as the worker
    // does, but cut at Character boundaries. Prefer a sentence end, then a
    // clause or space. Balance unpunctuated text so 97 characters don't produce
    // a 96-character clip followed by a single syllable.
    func voiceChunks(limit: Int) -> [String] {
        let text = self
        var remaining = text.unicodeScalars.count
        guard remaining > limit else { return [self] }
        var start = text.startIndex
        var result = [String]()
        while remaining > limit {
            let pieces = (remaining + limit - 1) / limit
            let target = (remaining + pieces - 1) / pieces
            var end = start
            var length = 0
            var rank = -1
            var width = 0
            for i in text[start...].indices {
                let ch = text[i]
                width += ch.unicodeScalars.count
                // A single oversized grapheme stays intact for system speech.
                if width > limit && i != start { break }
                let next = text.index(after: i)
                let decimal = ch == "." && next < text.endIndex && text[next].isNumber
                let score: Int
                if width < 6 || remaining - width < 6 { score = 0 }
                else if ch.isNewline || "。！？!?…".contains(ch) || (ch == "." && !decimal) { score = 4 }
                else if "，、；：,;:".contains(ch) || ch.isWhitespace { score = 3 }
                else if ch.isNumber || decimal { score = 1 }
                else { score = 2 }
                if score > rank || (score == rank && abs(width - target) < abs(length - target)) {
                    end = next
                    length = width
                    rank = score
                }
            }
            result.append(String(text[start..<end]))
            start = end
            remaining -= length
        }
        if start < text.endIndex {
            result.append(String(text[start...]))
        }
        return result
    }
}

struct LabelText: Equatable {
    let text: String
    let x: Int
    let y: Int

    let key: String

    init(text: String, x: Int, y: Int) {
        self.text = text
        self.x = x
        self.y = y
        key = Self.key(for: text)
    }

    static func key(for text: String) -> String {
        text.folding(
            options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
        )
        .filter { $0.isLetter || $0.isNumber || "+-=%".contains($0) }
    }

    // A normalized prefix length is not an offset into the original string.
    // Keep the spelling, punctuation and voice routing of the remaining text.
    func after(_ prefix: String) -> String {
        guard !prefix.isEmpty else { return text }
        var remaining = prefix.count
        for index in text.indices {
            let units = Self.key(for: String(text[index])).count
            if remaining <= 0 && units > 0 { return String(text[index...]) }
            remaining -= units
        }
        return ""
    }

    // Only a shared, complete line or sentence is evidence of a revision.
    // "Walk east" -> "Walk west" must not leave a fragment like "west".
    func unchangedOpening(of old: String) -> String? {
        guard !key.hasPrefix(old), !old.hasPrefix(key) else { return nil }
        let shared = zip(key, old).prefix { $0 == $1 }.count
        guard shared >= 4 else { return nil }
        var length = 0
        var boundary = 0
        for i in text.indices {
            let ch = text[i]
            length += Self.key(for: String(ch)).count
            if length > shared { break }
            let next = text.index(after: i)
            if ch == ".", next < text.endIndex, text[next].isNumber { continue }
            if ch.isNewline || "。！？.!?；;".contains(ch) {
                boundary = length
            }
        }
        return boundary >= 4 ? String(key.prefix(boundary)) : nil
    }
}

struct Reply: Equatable {
    let text: String
    let key: String
    // Delivery to Speaker is not proof of playback. The complete revision
    // lets it replace a still-silent predecessor instead of reading both tails.
    struct Edit: Equatable {
        let previousKeys: [String]
        let fullText: String
    }
    var edit: Edit?
}

// One tracker per capture session. Compare whole bubbles before computing
// suffixes: a second overlay can report the same reply at a different stage.
struct ReplyTracker {
    private static let streamWindow: TimeInterval = 2.8

    private struct Recent {
        let at: TimeInterval
        let x: Int
        let y: Int

        init(_ label: LabelText, at: TimeInterval) {
            self.at = at
            x = label.x
            y = label.y
        }

        func near(_ label: LabelText) -> Bool {
            abs(x - label.x) < 24 && abs(y - label.y) < 24
        }
    }

    private struct Candidate {
        var label: LabelText
        var key: String
        let spokenPrefix: String
        let first: TimeInterval
        var changed: TimeInterval
        var previousKeys: [String]?

        // Leave more time for an unfinished word. Bound the wait for a very
        // long stream, then speak only its new suffix on later updates.
        var deadline: TimeInterval {
            let complete = label.text.last.map { "。！？.!?".contains($0) } ?? false
            return min(first + ReplyTracker.streamWindow, changed + (complete ? 0.4 : 0.85))
        }
    }

    private var visible = [UInt32: [LabelText]]()
    // A blank frame can occur between two edits. Retain just the row keys
    // and anchor of the last nonempty layout, with the same limit as retired.
    private var layouts = [UInt32: (anchor: Recent, keys: [String])]()
    private var retired = [String: Recent]()
    private var pending = [Candidate]()
    private var recognizing = Set<UInt32>()

    var deadline: TimeInterval? {
        guard let next = pending.first else { return nil }
        // A new frame has arrived but Vision is still processing it. Do not
        // commit an obsolete prefix during that gap. Keep the streaming cap.
        for id in recognizing {
            if let rows = visible[id], rows.contains(where: { $0.key == next.key })
                || rows.map(\.key).joined() == next.key {
                return next.first + Self.streamWindow
            }
        }
        return next.deadline
    }

    mutating func changing(window: UInt32) { recognizing.insert(window) }

    mutating func remove(window: UInt32, at now: TimeInterval) {
        recognizing.remove(window)
        if let old = visible.removeValue(forKey: window), let first = old.first {
            let keys = old.map(\.key)
            let key = keys.joined()
            // A partially obscured bubble can show only its first/last
            // lines. Keep the last complete layout through this short gap.
            let previous = layouts[window]?.keys.joined() ?? ""
            let clipped = key.count >= 3 && previous != key &&
                (previous.hasPrefix(key) || previous.hasSuffix(key))
            if !clipped {
                layouts[window] = (Recent(first, at: now), keys)
            }
            for label in old { retired[label.key] = Recent(label, at: now) }
            // Keep the row layout across a blank frame or replaced overlay.
            // The rows may be pending or already spoken. A later single label
            // extending their union should contribute only the new suffix.
            if old.count > 1 { retired[key] = Recent(first, at: now) }
        }
        prune(at: now)
    }

    private mutating func prune(at now: TimeInterval) {
        layouts = layouts.filter { now - $0.value.anchor.at < 8 }
        if layouts.count > 128, let oldest = layouts.min(by: { $0.value.anchor.at < $1.value.anchor.at }) {
            layouts[oldest.key] = nil
        }
        retired = retired.filter { now - $0.value.at < 8 }
        if retired.count > 128 {
            let oldest = retired.sorted { $0.value.at < $1.value.at }.prefix(retired.count - 128)
            for entry in oldest { retired[entry.key] = nil }
        }
    }

    mutating func update(_ labels: [LabelText], window: UInt32, readInitial: Bool,
                         newerFrame: Bool = false, at now: TimeInterval) {
        let previous = visible[window]
        var currentKeys = Set<String>()
        let current = labels.filter { !$0.key.isEmpty && currentKeys.insert($0.key).inserted }
        // A wrapped reply may be recognized as adjacent rows in one frame
        // and as one bubble in the next. Match the entire ordered sequence.
        let stacks = Set(visible.values.filter { $0.count > 1 }.map { $0.map(\.key).joined() })
        remove(window: window, at: now)
        if newerFrame { changing(window: window) }
        let elsewhere = Set(visible.values.flatMap { $0.map(\.key) })
        let queued = Set(pending.map(\.key))
        let known = Set(retired.keys).union(elsewhere).union(queued).union(stacks)
        visible[window] = current
        for key in currentKeys { retired[key] = nil }
        guard previous != nil || readInitial else { return }
        if revise(current, window: window, continuous: previous?.isEmpty == false, known: known, at: now) {
            return
        }

        let candidates = Self.unwrapped(current, currentKeys: currentKeys, known: known)
        for label in candidates {
            let key = label.key
            if known.contains(key) {
                if let i = pending.firstIndex(where: { $0.key == key }) { pending[i].label = label }
                continue
            }

            // Coexisting labels are independent, except for a pending
            // fragment still on screen while its replacement animates in.
            let single = current.count == 1
            // A clipped frame sometimes shows only the last line. Keep
            // one- and two-character replies eligible as independent answers.
            if single, let previous, previous.count == 1, key.count >= 3,
               previous[0].key.hasSuffix(key) { continue }
            let related = known.filter { old in
                guard !currentKeys.contains(old) || queued.contains(old),
                      key.hasPrefix(old) || old.hasPrefix(key) else {
                    return false
                }
                if min(old.count, key.count) >= 4 { return true }
                // A very short fragment can move far as its bubble expands.
                // Do not treat an unrelated short entry in history as a prefix.
                if queued.contains(old) || stacks.contains(old) { return true }
                if single && (elsewhere.contains(old) ||
                    (previous?.count == 1 && previous?.first?.key == old)) { return true }
                if let last = retired[old], now - last.at <= Self.streamWindow, last.near(label) {
                    return true
                }
                return elsewhere.contains(old) && visible.values.contains { rows in
                    rows.contains { $0.key == old && Recent($0, at: now).near(label) }
                }
            }
            // A shorter OCR frame must not roll the spoken prefix backwards.
            if related.contains(where: { $0.hasPrefix(key) }) { continue }
            let prefix = related.max { $0.count < $1.count } ?? ""
            if let i = pending.firstIndex(where: { $0.key == prefix }) {
                pending[i].label = label
                pending[i].key = key
                pending[i].changed = now
            } else {
                pending.append(Candidate(label: label, key: key, spokenPrefix: prefix,
                                         first: now, changed: now))
            }
        }
    }

    // An edit of the final lines is neither an append nor a new reply. Match
    // the complete layout so a change in Vision's row grouping doesn't make
    // the middle English line look new. Never combine coexisting versions.
    private mutating func revise(_ rows: [LabelText], window: UInt32, continuous: Bool,
                                 known: Set<String>, at now: TimeInterval) -> Bool {
        guard let first = rows.first else { return false }
        var oldKeys: [String]
        if let prior = layouts[window], continuous || prior.anchor.near(first) {
            oldKeys = prior.keys
        } else if let mirror = visible.filter({ $0.key != window && !$0.value.isEmpty })
            .min(by: { $0.key < $1.key }) {
            oldKeys = mirror.value.map(\.key)
        } else if let other = layouts.values.filter({ $0.anchor.near(first) })
            .max(by: { $0.anchor.at < $1.anchor.at }) {
            oldKeys = other.keys
        } else { return false }
        let current = rows.map(\.key).joined()
        let prior = oldKeys.joined()
        if prior == current { return false }
        if current.count >= 3 && prior.hasSuffix(current) { return true }
        // An unaffected neighbor below the revision keeps its own identity
        // and pending position. Do not attach it to the replacement tail.
        var changed = rows[...]
        while changed.count > 1, oldKeys.count > 1, changed.last?.key == oldKeys.last {
            changed.removeLast()
            oldKeys.removeLast()
        }
        let old = oldKeys.joined()
        let merged = changed.count == 1 ? first :
            LabelText(text: changed.map(\.text).joined(separator: "\n"), x: first.x, y: first.y)
        guard !rows.contains(where: { $0.key == old }), !oldKeys.contains(merged.key),
              let head = merged.unchangedOpening(of: old) else { return false }

        // Pending pieces have not reached the speaker. Replace them in FIFO
        // position, preserving the original stream deadline and spoken offset.
        var offset = head
        var start = now
        var position = pending.endIndex
        let keys = pending.contains(where: { $0.key == old }) ? [old] : oldKeys
        var previousKeys = keys
        for i in keys.indices.reversed() {
            guard let index = pending.lastIndex(where: { $0.key == keys[i] }) else { break }
            let replaced = pending.remove(at: index)
            if let earlier = replaced.previousKeys { previousKeys = earlier }
            position = min(position, index)
            start = min(start, replaced.first)
            let spoken = keys[..<i].joined() + replaced.spokenPrefix
            if spoken.count < offset.count { offset = spoken }
            retired[old] = nil
            retired[keys[i]] = nil
        }
        if !known.contains(merged.key) {
            let update = Candidate(label: merged, key: merged.key, spokenPrefix: offset,
                                   first: start, changed: now, previousKeys: previousKeys)
            pending.insert(update, at: min(position, pending.endIndex))
        }
        return true
    }

    // Only regroup the rows spanned by an old prefix. A separate new bubble
    // below a wrapped passage must still get its own key and queue position.
    private static func unwrapped(_ rows: [LabelText], currentKeys: Set<String>,
                                  known: Set<String>) -> [LabelText] {
        guard rows.count > 1, let first = rows.first else { return rows }
        let joined = rows.map(\.key).joined()
        if known.contains(joined) { return [] }
        let prefixes = known.filter { old in
            old.count > first.key.count && !currentKeys.contains(old) &&
                (joined.hasPrefix(old) || old.hasPrefix(joined))
        }
        guard let longest = prefixes.max(by: { $0.count < $1.count }) else { return rows }
        let length = longest.count
        if length > joined.count { return [] }
        var consumed = 0
        for i in rows.indices {
            let end = consumed + rows[i].key.count
            if end == length { return Array(rows.dropFirst(i + 1)) }
            if end > length {
                // A stable stack with only its final bubble growing needs
                // ordinary per-bubble streaming, not a synthetic joint reply.
                if rows[..<i].allSatisfy({ known.contains($0.key) }),
                   known.contains(String(longest.dropFirst(consumed))) { return rows }
                let merged = LabelText(text: rows[...i].map(\.text).joined(separator: " "),
                                       x: first.x, y: first.y)
                return [merged] + rows.dropFirst(i + 1)
            }
            consumed = end
        }
        return rows
    }

    mutating func takeReady(at now: TimeInterval) -> [Reply] {
        var result: [Reply] = []
        while let deadline, deadline <= now {
            let first = pending.removeFirst()
            let text = first.label.after(first.spokenPrefix)
            guard !text.isEmpty else { continue }
            let edit = first.spokenPrefix.isEmpty ? nil : Reply.Edit(
                previousKeys: first.previousKeys ?? [first.spokenPrefix], fullText: first.label.text)
            result.append(Reply(text: text, key: first.key, edit: edit))
        }
        return result
    }

    mutating func discardPending() { pending.removeAll() }
}

// Static frames are not resubmitted by ScreenCaptureKit. A reply must become
// ready on its own, even when its last frame is the only one we ever see.
@MainActor
final class ReplyBuffer {
    private var tracker = ReplyTracker()
    private var timer: Task<Void, Never>?
    private let deliver: ([Reply]) -> Void
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    init(deliver: @escaping ([Reply]) -> Void) { self.deliver = deliver }

    func changing(window: UInt32) { tracker.changing(window: window) }

    func update(_ labels: [LabelText], window: UInt32, readInitial: Bool, newerFrame: Bool = false) {
        tracker.update(labels, window: window, readInitial: readInitial, newerFrame: newerFrame, at: now)
        schedule()
    }

    func remove(window: UInt32) { tracker.remove(window: window, at: now) }

    func clear(reset: Bool = false) {
        timer?.cancel()
        timer = nil
        if reset { tracker = ReplyTracker() } else { tracker.discardPending() }
    }

    private func schedule() {
        timer?.cancel()
        let ready = tracker.takeReady(at: now)
        if !ready.isEmpty { deliver(ready) }
        guard let deadline = tracker.deadline else { timer = nil; return }
        let delay = max(0, deadline - now)
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            if !Task.isCancelled { self?.schedule() }
        }
    }
}
