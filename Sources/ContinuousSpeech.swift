import Foundation

// Queue text, not voice-specific fragments. Only macOS mode needs a
// language for every run. Serena gets the original bilingual utterance.
struct SpeechQueue {
    struct Item: Equatable {
        let text: String
        let system: Language?
        let key: String?
        let batch: UUID
        let startsFullReply: Bool
    }

    struct Clip {
        let items: [Item]
        let text: String
        var keys: Set<String> { Set(items.compactMap(\.key)) }
        var system: Language? { items.first?.system }
        var automatic: Bool { items.first?.key != nil }
    }

    private var items = [Item]()
    var isEmpty: Bool { items.isEmpty }

    mutating func clear() { items.removeAll() }

    mutating func append(_ text: String, key: String?, edit: Reply.Edit?, batch: UUID, serena: Bool) -> Bool {
        if let key, items.contains(where: { $0.key == key }) { return true }
        // Never replace an active or partially spoken draft. Its first
        // item has already left this queue, so only the new suffix is safe.
        if let edit, let key, let range = completeDraft(edit.previousKeys) {
            let replacement = Self.plan(edit.fullText, key: key, batch: items[range.lowerBound].batch,
                                        serena: serena, complete: true)
            guard !replacement.isEmpty else { return false }
            items.replaceSubrange(range, with: replacement)
            return true
        }
        let planned = Self.plan(text, key: key, batch: batch, serena: serena,
                                complete: key != nil && key == LabelText.key(for: text))
        items += planned
        return !planned.isEmpty
    }

    private static func plan(_ text: String, key: String?, batch: UUID, serena: Bool,
                             complete: Bool) -> [Item] {
        if serena {
            return QwenVoice.segments(text).enumerated().map { i, words in
                Item(text: words, system: nil, key: key, batch: batch, startsFullReply: complete && i == 0)
            }
        }
        return Passage.split(text).enumerated().map { i, part in
            Item(text: part.text, system: part.language, key: key, batch: batch, startsFullReply: complete && i == 0)
        }
    }

    private func completeDraft(_ previous: [String]) -> Range<Int>? {
        let combined = previous.joined()
        let keys = items.contains(where: { $0.key == combined }) ? [combined] : previous
        guard let first = keys.first, let start = items.firstIndex(where: { $0.key == first }) else { return nil }
        var end = start
        for key in keys {
            guard end < items.count, items[end].startsFullReply, items[end].key == key else { return nil }
            while end < items.count && items[end].key == key { end += 1 }
        }
        return start..<end
    }

    func next() -> Clip? {
        guard let first = items.first else { return nil }
        let single = Clip(items: [first], text: first.text)
        guard first.system == nil, first.startsFullReply, items.count > 1 else { return single }

        // Vision can deliver one short bilingual bubble as several rows.
        // Keep each row's identity for deduplication, but synthesize together.
        var text = first.text
        var count = 1
        for item in items.dropFirst() {
            guard item.batch == first.batch, item.startsFullReply, item.system == nil else { break }
            let expanded = text + " " + item.text
            guard QwenVoice.accepts(expanded) else { break }
            text = expanded
            count += 1
        }
        guard count > 1, text.contains(where: { Language.forLetter($0) == .mandarin }),
              text.contains(where: { Language.forLetter($0) == .english }) else { return single }
        return Clip(items: Array(items.prefix(count)), text: text)
    }

    // While an inference is in flight the tracker may replace its draft.
    // Only a still-current result can reach the audio device.
    func isCurrent(_ clip: Clip) -> Bool { items.starts(with: clip.items) }
    mutating func take(_ clip: Clip) { items.removeFirst(clip.items.count) }
    mutating func restore(_ clip: Clip) { items.insert(contentsOf: clip.items, at: 0) }

    // The user explicitly requested macOS speech after a failed start.
    // Only unsounded items remain in this queue.
    mutating func useSystem() {
        items = items.flatMap {
            Self.plan($0.text, key: $0.key, batch: $0.batch, serena: false, complete: $0.startsFullReply)
        }
    }
}
