import Foundation
// Blueprint: | `TranscriptStretch.swift` | The conversation a reader has been sent, and the stretch of it held in the text document: found by paragraph, message or fold, measured in estimated lines, formed around a place, slid as the reader moves, never across a place where rows are missing, and turned into the document's own edits |

struct TranscriptStretch {
    let reach: Int
    private(set) var paragraphs: [TranscriptRenderedParagraph] = []
    private(set) var joints: [(at: Int, joint: TranscriptJoint)] = []
    private(set) var apart: [String: TranscriptJoint] = [:]
    private var positions: [String: Int] = [:]
    private var messages: [String: [Int]] = [:]
    var held = 0..<0

    init(reach: Int) { self.reach = reach }

    var reachesStart: Bool { held.lowerBound == 0 }
    var reachesEnd: Bool { held.upperBound == paragraphs.count }

    func knows(_ id: String) -> Bool { positions[id] != nil }
    func position(of id: String) -> Int? { positions[id] }
    var messageIDs: Set<String> { Set(messages.keys) }
    func positions(ofMessage id: String) -> [Int] { messages[id] ?? [] }

    func segment(of position: Int) -> Range<Int> {
        let next = joints.firstIndex { $0.at > position } ?? joints.count
        return (next > 0 ? joints[next - 1].at : 0)..<(next < joints.count ? joints[next].at : paragraphs.count)
    }

    mutating func join(_ next: [String: TranscriptJoint]) {
        apart = next
        joints = next.compactMap { id, joint in (id.isEmpty ? paragraphs.count : positions[id]).map { (at: $0, joint: joint) } }.sorted { $0.at < $1.at }
    }

    func near(_ seen: Range<Int>, open: Set<String>) -> [(joint: TranscriptJoint, up: Bool)] {
        let segment = segment(of: seen.lowerBound)
        return joints.compactMap { at, joint in
            if at == segment.lowerBound, lower(from: seen.lowerBound, lines: reach * 2, in: segment, open: open) == at { return (joint, true) }
            if at == segment.upperBound, upper(from: seen.upperBound, lines: reach * 2, in: segment, open: open) == at { return (joint, false) }
            return nil
        }
    }

    func headline(of group: String) -> Int? {
        positions(ofMessage: group).first { position in
            if case .foldHeadline = paragraphs[position].block.kind { return true }
            return false
        }
    }

    @discardableResult
    mutating func replace(_ edits: [TranscriptParagraphEdit]) -> [TranscriptParagraphEdit] {
        guard let first = edits.first?.start else { return [] }
        var inverse: [TranscriptParagraphEdit] = []
        var shift = 0
        for edit in edits {
            inverse.append(TranscriptParagraphEdit(start: edit.start + shift, removed: edit.inserted.count,
                                                   inserted: Array(paragraphs[edit.start..<(edit.start + edit.removed)])))
            shift += edit.inserted.count - edit.removed
        }
        for paragraph in paragraphs[first...] {
            positions[paragraph.block.id] = nil
            messages[paragraph.block.messageID]?.removeLast()
            if messages[paragraph.block.messageID]?.isEmpty == true { messages[paragraph.block.messageID] = nil }
        }
        for edit in edits.reversed() {
            paragraphs.replaceSubrange(edit.start..<(edit.start + edit.removed), with: edit.inserted)
        }
        for position in first..<paragraphs.count {
            positions[paragraphs[position].block.id] = position
            messages[paragraphs[position].block.messageID, default: []].append(position)
        }
        return inverse
    }

    func moved(through edits: [TranscriptParagraphEdit]) -> Range<Int> {
        guard !held.isEmpty else { return paragraphs.count..<paragraphs.count }
        let before = edits.reduce(paragraphs.count) { $0 + $1.removed - $1.inserted.count }
        var lower = held.lowerBound, upper = held.upperBound
        for edit in edits {
            let end = edit.start + edit.removed, delta = edit.inserted.count - edit.removed
            if end <= held.lowerBound { lower += delta }
            else if edit.start < held.lowerBound { lower += edit.start - held.lowerBound }
            if edit.start < held.upperBound {
                upper += end <= held.upperBound ? delta : edit.start + edit.inserted.count - held.upperBound
            }
        }
        return lower..<max(lower, held.upperBound == before ? paragraphs.count : upper)
    }

    func edits(through edits: [TranscriptParagraphEdit], to target: Range<Int>) -> [TranscriptParagraphEdit] {
        var out: [TranscriptParagraphEdit] = []
        var inserted: [TranscriptRenderedParagraph] = []
        var kept = held.lowerBound
        func close(at next: Int) {
            guard next > kept || !inserted.isEmpty else { return }
            out.append(TranscriptParagraphEdit(start: kept - held.lowerBound, removed: next - kept, inserted: inserted))
            inserted = []
        }
        func run(_ range: Range<Int>, shift: Int) {
            let wanted = range.clamped(to: (target.lowerBound - shift)..<(target.upperBound - shift))
            guard !wanted.isEmpty else { return }
            let staying = wanted.clamped(to: held)
            guard !staying.isEmpty else {
                inserted += paragraphs[(wanted.lowerBound + shift)..<(wanted.upperBound + shift)]
                return
            }
            inserted += paragraphs[(wanted.lowerBound + shift)..<(staying.lowerBound + shift)]
            close(at: staying.lowerBound)
            kept = staying.upperBound
            inserted += paragraphs[(staying.upperBound + shift)..<(wanted.upperBound + shift)]
        }
        var old = 0, new = 0
        for edit in edits {
            run(old..<edit.start, shift: new - old)
            let start = new + edit.start - old
            new = start + edit.inserted.count
            old = edit.start + edit.removed
            inserted += paragraphs[(start..<new).clamped(to: target)]
        }
        run(old..<(old + paragraphs.count - new), shift: new - old)
        close(at: held.upperBound)
        return out
    }

    func around(_ position: Int, open: Set<String>) -> Range<Int> {
        let lines = reach + reach / 2, segment = segment(of: position)
        return lower(from: position, lines: lines, in: segment, open: open)..<upper(from: position, lines: lines, in: segment, open: open)
    }

    func isBounded(_ range: Range<Int>, open: Set<String>) -> Bool {
        lines(range, open: open, upTo: reach * 8) <= reach * 8
    }

    func next(seen: Range<Int>, open: Set<String>, keeps: () -> Bool) -> Range<Int>? {
        let first = max(held.lowerBound, seen.lowerBound), last = min(seen.upperBound, held.upperBound), segment = segment(of: held.lowerBound)
        let above = lines(held.lowerBound..<first, open: open, upTo: reach * 3)
        if held.lowerBound > segment.lowerBound, above < reach {
            return lower(from: held.lowerBound, lines: reach / 2, in: segment, open: open)..<held.upperBound
        }
        let below = lines(last..<held.upperBound, open: open, upTo: reach * 3)
        if held.upperBound < segment.upperBound, below < reach {
            return held.lowerBound..<upper(from: held.upperBound, lines: reach / 2, in: segment, open: open)
        }
        guard above > reach * 3 || below > reach * 3, !keeps() else { return nil }
        if above > reach * 3 {
            let start = lower(from: first, lines: reach * 2, in: segment, open: open)
            if start > held.lowerBound { return start..<held.upperBound }
        }
        if below > reach * 3 {
            let end = upper(from: last, lines: reach * 2, in: segment, open: open)
            if end < held.upperBound { return held.lowerBound..<end }
        }
        return nil
    }

    private func lower(from position: Int, lines goal: Int, in segment: Range<Int>, open: Set<String>) -> Int {
        var position = position, lines = 0
        while position > segment.lowerBound, lines < goal {
            position -= 1
            lines += Self.lines(paragraphs[position].block, open: open)
        }
        return position
    }

    private func upper(from position: Int, lines goal: Int, in segment: Range<Int>, open: Set<String>) -> Int {
        var position = position, lines = 0
        while position < segment.upperBound, lines < goal {
            lines += Self.lines(paragraphs[position].block, open: open)
            position += 1
        }
        return position
    }

    private func lines(_ range: Range<Int>, open: Set<String>, upTo limit: Int) -> Int {
        var lines = 0
        for position in range {
            lines += Self.lines(paragraphs[position].block, open: open)
            if lines > limit { break }
        }
        return lines
    }

    static func lines(_ block: TranscriptBlock, open: Set<String>) -> Int {
        if let group = block.foldGroup, !open.contains(group) { return 0 }
        if case .attachment = block.kind { return 15 }
        return 1 + block.source.utf8.count / 80
    }
}
