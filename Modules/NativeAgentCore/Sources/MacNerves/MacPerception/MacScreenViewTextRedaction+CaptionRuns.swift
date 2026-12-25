import Foundation
// Blueprint: | `MacScreenViewTextRedaction+CaptionRuns.swift` | The one decision on boxes with text, for the accessibility tree and for OCR: a caption names the nearest run beside or right under it that reads as its secret, whole, and the empty field beside it |

extension MacScreenViewTextRedaction {
    struct CaptionBox {
        let frame: MacAXFrame, text: String, field: Bool

        init(frame: MacAXFrame, text: String, field: Bool = false) {
            self.frame = frame
            self.text = text
            self.field = field
        }

        var isSpaced: Bool { text.contains(where: \.isWhitespace) }
        var isSeparator: Bool { !text.isEmpty && !text.contains { $0.isLetter || $0.isNumber } }
        var isCodeLike: Bool { text.contains(where: \.isNumber) || !text.isEmpty && !text.contains(where: \.isLowercase) }
        var isOneCharacter: Bool { text.count <= 1 && (!field || frame.w <= 2 * frame.h) }
        var isOnlyCaption: Bool { !field && !text.contains(where: \.isNumber) && CaptionKinds(caption: text).any }
        var phraseWords: [Substring]? {
            let words = text.split { $0.isWhitespace || $0 == "." || $0 == ")" }.filter { !$0.allSatisfy(\.isNumber) }
            let alike = !words.isEmpty && words.allSatisfy { (3...8).contains($0.count) && $0.allSatisfy { $0.isLetter && $0.isLowercase } }
            return alike ? words : nil
        }
    }

    enum CaptionSide: Hashable { case left, right, under, within }

    static func captionReach(_ caption: MacAXFrame) -> Double { 15 * caption.h }

    static func captionStands(_ caption: MacAXFrame, to value: MacAXFrame, reach: Double) -> (side: CaptionSide, distance: Double)? {
        guard caption.w > 0, caption.h > 0, value.w > 0, value.h > 0 else { return nil }
        let right = value.x - caption.x - caption.w, left = caption.x - value.x - value.w, under = value.y - caption.y - caption.h
        let onRow = under < 0 && caption.y < value.y + value.h && max(left, right) >= -1
        guard onRow || under >= -caption.h / 4 && max(left, right) < 0 else { return nil }
        let distance = onRow ? max(left, right) : under
        guard distance <= reach else { return nil }
        let beside: CaptionSide = right >= left ? .right : .left
        return (onRow ? beside : .under, max(0, distance))
    }

    static func captionNames(_ kinds: CaptionKinds, at caption: MacAXFrame?, among boxes: [CaptionBox]) -> [Int: CaptionKinds] {
        var named: [Int: CaptionKinds] = [:]
        var fields: Set<CaptionSide> = [], ended: Set<CaptionSide> = []
        for (start, side) in captionOrder(of: boxes, from: caption) where !ended.contains(side) {
            let box = boxes[start]
            let run = captionRun(from: start, among: boxes, kinds: kinds)
            if !run.isEmpty {
                for index in run { named[index] = kinds.reason(for: boxes[index].text) == nil ? kinds.asPiece() : kinds }
                if kinds.seed || box.field || run.contains(where: { boxes[$0].text.contains(where: \.isNumber) }) { return named }
                continue
            }
            guard box.field else { continue }
            if fields.insert(side).inserted { named[start] = kinds }
            if box.text.isEmpty, side != .within { ended.insert(side) }
        }
        return named
    }

    private static func captionOrder(of boxes: [CaptionBox], from caption: MacAXFrame?) -> [(index: Int, side: CaptionSide)] {
        guard let caption else { return readingOrder(Array(boxes.indices), of: boxes).map { ($0, .within) } }
        return boxes.indices.compactMap { index in
            captionStands(caption, to: boxes[index].frame, reach: captionReach(caption)).map { (index: index, side: $0.side, distance: $0.distance) }
        }.sorted {
            if ($0.side == .left) != ($1.side == .left) { return $1.side == .left }
            return $0.distance != $1.distance ? $0.distance < $1.distance
                : abs(boxes[$0.index].frame.x - caption.x) < abs(boxes[$1.index].frame.x - caption.x)
        }.map { ($0.index, $0.side) }
    }

    private static func captionRun(from first: Int, among boxes: [CaptionBox], kinds: CaptionKinds) -> [Int] {
        let start = boxes[first]
        func qualifies(_ run: [Int]) -> Bool { kinds.reason(for: run.map { boxes[$0].text }.joined()) != nil }
        func alone(_ box: CaptionBox) -> Bool { !box.isSpaced && !box.isOnlyCaption }
        if start.isOneCharacter {
            let row = contiguous(from: first, among: boxes) { from, to in
                to.isOneCharacter && to.field == start.field && gap(from, to, over: 2)
            }
            return row.count > 1 && (start.field || qualifies(row)) ? row : []
        }
        if kinds.seed {
            if start.phraseWords != nil {
                let phrase = contiguous(from: first, among: boxes) { from, to in
                    (gap(from, to, over: 6) || rowBelow(from, to, over: 2)) && to.phraseWords != nil
                }
                if isRecoveryPhrase(phrase.compactMap { boxes[$0].phraseWords }.joined().joined(separator: " "), labeled: true) { return phrase }
            }
            if !start.field, !start.text.contains(where: \.isLetter) { return [] }
        }
        guard !start.isOnlyCaption else { return [] }
        let whole = qualifies([first])
        guard !start.isSpaced else { return whole ? [first] : [] }
        let row = contiguous(from: first, among: boxes) { from, to in
            guard gap(from, to, over: 2), alone(to) else { return false }
            let bridged = !whole || from.isSeparator || to.isSeparator || from.text.count == to.text.count
            return from.isCodeLike && to.isCodeLike && bridged || gap(from, to, over: 0.5)
        }
        return row.count > 1 && qualifies(row) ? row : whole ? [first] : []
    }

    private static func gap(_ from: CaptionBox, _ to: CaptionBox, over heights: Double) -> Bool {
        let a = from.frame, b = to.frame, short = min(a.h, b.h)
        guard min(a.y + a.h, b.y + b.h) - max(a.y, b.y) >= short / 2 else { return false }
        let beside = max(b.x - a.x - a.w, a.x - b.x - b.w)
        return beside >= -short / 4 && beside <= heights * max(a.h, b.h)
    }

    private static func rowBelow(_ from: CaptionBox, _ to: CaptionBox, over heights: Double) -> Bool {
        let a = from.frame, b = to.frame
        let below = max(b.y - a.y - a.h, a.y - b.y - b.h)
        return a.x < b.x + b.w && a.x + a.w > b.x && below >= -min(a.h, b.h) / 4 && below <= heights * max(a.h, b.h)
    }

    private static func contiguous(from first: Int, among boxes: [CaptionBox], joins: (CaptionBox, CaptionBox) -> Bool) -> [Int] {
        var run = [first], next = 0
        var rest = boxes.indices.filter { $0 != first }
        while next < run.count {
            let from = boxes[run[next]]
            next += 1
            rest.removeAll { index in
                guard joins(from, boxes[index]) else { return false }
                run.append(index)
                return true
            }
        }
        return readingOrder(run, of: boxes)
    }

    private static func readingOrder(_ indices: [Int], of boxes: [CaptionBox]) -> [Int] {
        var rows: [[Int]] = []
        for index in indices.sorted(by: { boxes[$0].frame.y < boxes[$1].frame.y }) {
            let frame = boxes[index].frame
            if let head = rows.last?.first, boxes[head].frame.y + boxes[head].frame.h / 2 > frame.y { rows[rows.count - 1].append(index) }
            else { rows.append([index]) }
        }
        return rows.flatMap { $0.sorted { boxes[$0].frame.x < boxes[$1].frame.x } }
    }
}
