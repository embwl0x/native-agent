import Foundation
import NativeAgentShared
// Blueprint: | `DictatedSpan.swift` | `DictatedSpan`: the selection awaiting speech, then where the recording sits in the draft, with each edit held against its audio range across revisions and through Send; `EditedRange`: the range the editor says was edited, several edits read as one |

struct EditedRange: Equatable {
    let range: Range<Int>
    let count: Int

    func then(_ next: EditedRange) -> EditedRange {
        let low = min(range.lowerBound, next.range.lowerBound)
        let high = max(range.lowerBound + count, next.range.upperBound)
        return EditedRange(range: low..<(high - count + range.count), count: high - low + next.count - next.range.count)
    }

    func turns(_ old: String, into new: String) -> Bool {
        range.upperBound <= old.utf16.count && old.utf16.count - range.count + count == new.utf16.count
    }
}

struct DictatedSpan: Equatable, Codable {
    private(set) var range: Range<Int>
    private(set) var lead = false
    private(set) var trail = false
    private var isOpen: Bool

    var owned: Range<Int> { (range.lowerBound - (lead ? 1 : 0))..<(range.upperBound + (trail ? 1 : 0)) }

    init(replacing selection: Range<Int>) { range = selection; isOpen = true }

    mutating func stand(at start: Int, count: Int, lead: Bool, trail: Bool) {
        (range, self.lead, self.trail) = (start..<(start + count), lead, trail)
    }

    func words(in text: String) -> String {
        let whole = text as NSString
        let start = min(range.lowerBound, whole.length)
        return whole.substring(with: NSRange(location: start, length: min(range.count, whole.length - start)))
    }

    mutating func follow(_ edit: EditedRange) {
        let change = edit.range
        guard !change.isEmpty || edit.count > 0 else { return }
        let shift = edit.count - change.count
        let waiting = isOpen && stretches == nil
        let extendsLast = isOpen && !waiting && !range.isEmpty && change.isEmpty && change.lowerBound == range.upperBound
        let after = change.lowerBound >= range.upperBound && !extendsLast
        let extendsFirst = isOpen && change.isEmpty && change.lowerBound == range.lowerBound && stretches?.first?.typed == true
        if change.upperBound <= range.lowerBound && !extendsFirst {
            if change.upperBound == range.lowerBound { lead = false }
            range = (range.lowerBound + shift)..<(range.upperBound + shift)
        } else if after && !extendsFirst {
            if change.lowerBound == range.upperBound { trail = false }
        } else if waiting {
            let caret = change.lowerBound + edit.count
            range = caret..<caret
        } else {
            if change.lowerBound < range.lowerBound { lead = false }
            if change.upperBound > range.upperBound { trail = false }
            let next = min(range.lowerBound, change.lowerBound)..<(max(range.upperBound, change.upperBound) + shift)
            typed(change, shift: next.count - range.count)
            range = next
        }
    }

    private struct Stretch: Codable, Equatable {
        let length: Int
        let time: Range<Double>?
        let segments: Range<Int>
        var typed = false

        var middle: Double? { time.map { ($0.lowerBound + $0.upperBound) / 2 } }

        static func covering(_ parts: ArraySlice<Stretch>, length: Int) -> Stretch {
            let times = parts.compactMap(\.time)
            var time: Range<Double>?
            if times.count == parts.count, let start = times.map(\.lowerBound).min(), let end = times.map(\.upperBound).max() {
                time = start..<end
            }
            let lower = parts.first?.segments.lowerBound ?? 0
            let upper = parts.last?.segments.upperBound ?? lower
            return Stretch(length: length, time: time, segments: lower..<upper, typed: true)
        }
    }

    private var stretches: [Stretch]?

    var hasCorrections: Bool { stretches?.contains(where: \.typed) == true }

    var correctedSegments: [Int]? {
        stretches?.filter(\.typed).flatMap { $0.segments }
    }

    mutating func close(agreed: Bool) {
        isOpen = false
        lead = false
        trail = false
        if !agreed { stretches = nil }
    }

    private mutating func typed(_ change: Range<Int>, shift: Int) {
        guard var parts = stretches, !parts.isEmpty else { return }
        let start = max(0, change.lowerBound - range.lowerBound)
        let end = min(range.count, change.upperBound - range.lowerBound)
        var first = 0, low = 0
        while first < parts.count - 1 {
            let high = low + parts[first].length
            if high > start || (high == start && start == end && (parts[first].typed || !parts[first + 1].typed)) { break }
            low = high
            first += 1
        }
        var last = first, high = low + parts[first].length
        while high < end, last + 1 < parts.count {
            last += 1
            high += parts[last].length
        }
        let stretch = Stretch.covering(parts[first...last], length: high - low + shift)
        parts.replaceSubrange(first...last, with: [stretch])
        stretches = parts
    }

    private static func map(_ hypothesis: SpeechUtterance.Hypothesis) -> [Stretch] {
        let segments = hypothesis.segments
        guard let ranges = hypothesis.segmentRanges else {
            return [Stretch(length: hypothesis.text.utf16.count, time: nil, segments: segments.indices)]
        }
        var parts: [Stretch] = []
        let text = hypothesis.text as NSString
        var gap = 0
        for (index, segment) in segments.enumerated() where !ranges[index].isEmpty {
            let source = text.substring(with: NSRange(ranges[index]))
            let spaces = source.reversed().prefix(while: \.isWhitespace).reduce(0) { $0 + $1.utf16.count }
            let length = gap + ranges[index].count - spaces
            gap = spaces
            guard length > 0 else { continue }
            let end = segment.timestamp + segment.duration
            let time = segment.timestamp.isFinite && end.isFinite && segment.timestamp >= 0 && segment.timestamp < end
                ? segment.timestamp..<end : nil
            if let last = parts.last, last.time == time || !source.contains(where: { $0.isLetter || $0.isNumber }) {
                parts[parts.count - 1] = Stretch(length: last.length + length, time: last.time,
                                                 segments: last.segments.lowerBound..<(index + 1))
            } else {
                parts.append(Stretch(length: length, time: time, segments: index..<(index + 1)))
            }
        }
        return parts
    }

    mutating func joined(heard: String, shown: String, now: SpeechUtterance.Hypothesis) -> String? {
        let fresh = Self.map(now)
        guard let old = stretches, hasCorrections else {
            stretches = fresh
            return now.text
        }
        let mine = shown as NSString, incoming = now.text as NSString
        let edges = fresh.reduce(into: [0]) { $0.append(($0.last ?? 0) + $1.length) }
        guard edges.last == incoming.length, old.reduce(0, { $0 + $1.length }) == mine.length else { return nil }
        let centers = fresh.compactMap(\.middle)
        var offset = 0, cursor = 0
        var joined = "", mapped: [Stretch] = []
        for (index, part) in old.enumerated() {
            defer { offset += part.length }
            guard part.typed else { continue }
            let typed = mine.substring(with: NSRange(location: offset, length: part.length))
            guard let time = part.time, centers.count == fresh.count else {
                return appendKnown(heard: heard, shown: shown, now: now, fresh: fresh)
            }
            let first = centers.firstIndex { $0 >= time.lowerBound } ?? centers.endIndex
            var end = centers[first...].firstIndex { $0 >= time.upperBound } ?? centers.endIndex
            while index == old.count - 1, end - first > max(1, part.segments.count), (fresh[end - 1].time?.upperBound ?? 0) > time.upperBound { end -= 1 }
            let sameSound = fresh[first..<end]
            let spansNeighbor = old.indices.contains { other in
                guard other != index, let middle = old[other].middle else { return false }
                return sameSound.contains { $0.time?.contains(middle) == true }
            }
            let divided = part.middle.map { middle in
                fresh.indices.contains { !sameSound.indices.contains($0) && fresh[$0].time?.contains(middle) == true }
            } ?? false
            let revised = incoming.substring(with: NSRange(edges[first]..<edges[end]))
            let extendsPhrase = index == old.count - 1 && sameSound.count == 1 && revised != typed &&
                revised.trimmingCharacters(in: .whitespacesAndNewlines).contains(where: \.isWhitespace) &&
                ((sameSound.first?.time?.upperBound ?? 0) > time.upperBound || now.text.hasPrefix(shown) || now.text.hasPrefix(heard))
            guard first >= cursor, !spansNeighbor, !divided, !extendsPhrase else {
                return appendKnown(heard: heard, shown: shown, now: now, fresh: fresh)
            }
            joined += incoming.substring(with: NSRange(edges[cursor]..<edges[first]))
            mapped += fresh[cursor..<first]
            let lower = fresh[first...].first?.segments.lowerBound ?? now.segments.count
            let upper = sameSound.last?.segments.upperBound ?? lower
            joined += typed
            mapped.append(Stretch(length: part.length, time: time, segments: lower..<upper, typed: true))
            cursor = end
        }
        joined += incoming.substring(from: edges[cursor])
        mapped += fresh[cursor...]
        stretches = mapped
        return joined
    }

    private mutating func appendKnown(heard: String, shown: String, now: SpeechUtterance.Hypothesis, fresh: [Stretch]) -> String? {
        func count(_ words: String) -> Int { words.split(whereSeparator: \.isWhitespace).count }
        let prefixes = count(shown) < count(heard) ? [heard] : heard.utf16.count > shown.utf16.count ? [heard, shown] : [shown, heard]
        for prefix in prefixes where !prefix.isEmpty && now.text.hasPrefix(prefix) {
            let tail = now.text.dropFirst(prefix.count)
            guard tail.isEmpty || tail.first?.isWhitespace == true || tail.first?.isPunctuation == true else { continue }
            let words = shown + String(tail)
            let limit = now.text.utf16.count - tail.utf16.count
            let untouched = stretches?.prefix(while: { !$0.typed }).reduce(0) { $0 + $1.length } ?? 0
            var start = 0, end = 0, offset = 0
            while end < fresh.count, offset < limit {
                offset += fresh[end].length
                end += 1
                if offset <= untouched { start = end }
            }
            let length = offset - limit + shown.utf16.count - fresh[..<start].reduce(0) { $0 + $1.length }
            guard start < end, length >= 0 else { return nil }
            let kept = Stretch.covering(fresh[start..<end], length: length)
            stretches = Array(fresh[..<start]) + [kept] + Array(fresh[end...])
            return words
        }
        return nil
    }
}
