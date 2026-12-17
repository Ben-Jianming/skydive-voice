import Foundation

enum Language: String, Equatable {
    case mandarin = "zh-CN"
    case english = "en-US"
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
            guard let first = ch.unicodeScalars.first else { continue }
            let next: Language?
            switch first.value {
            case 0x3400...0x4dbf, 0x4e00...0x9fff, 0xf900...0xfaff, 0x20000...0x323af, 0x3007:
                next = .mandarin
            case 65...90, 97...122, 0xc0...0x24f, 0x1e00...0x1eff, 0xff21...0xff3a, 0xff41...0xff5a:
                next = ch.isLetter ? .english : nil
            default: next = nil
            }
            guard let next else {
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

struct LabelText: Equatable {
    let text: String
    let x: Int
    let y: Int
    var key: String {
        text.folding(
            options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
        )
        .filter { $0.isLetter || $0.isNumber || "+-=%".contains($0) }
    }
}

// Frames are complete snapshots of one overlay. A brief blank during an animation
// must not cause existing labels to be narrated a second time.
struct ReplyTracker {
    private var previous: [LabelText] = []
    private var seen = [String: TimeInterval]()
    private var primed = false
    let readInitial: Bool
    init(readInitial: Bool) { self.readInitial = readInitial }

    mutating func update(_ labels: [LabelText], at now: TimeInterval) -> [String] {
        let active = labels.filter { !$0.key.isEmpty }
        let stillVisible = Set(previous.map(\.key))
        seen = seen.filter { now - $0.value < 3 || stillVisible.contains($0.key) }
        for key in stillVisible { seen[key] = now }
        var replies: [String] = []
        let currentKeys = Set(active.map(\.key))
        for label in active {
            let key = label.key
            defer { seen[key] = now }
            guard primed || readInitial, seen[key] == nil else { continue }
            // If a streaming label grows in place, read only the new portion.
            if let old = previous.first(where: {
                abs($0.x - label.x) < 18 && abs($0.y - label.y) < 18 && !currentKeys.contains($0.key)
                    && $0.key.count >= 4 && label.text.hasPrefix($0.text)
                    && (label.text.dropFirst($0.text.count).first?.isLetter != true
                        || $0.text.last?.isASCII == false)
            }) {
                let suffix = label.text.dropFirst(old.text.count).trimmingCharacters(
                    in: .whitespacesAndNewlines)
                if !suffix.isEmpty { replies.append(suffix) }
            } else {
                replies.append(label.text)
            }
        }
        primed = true
        previous = active
        return replies
    }
}
