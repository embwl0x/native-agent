import CoreGraphics
// Blueprint: | `TranscriptConversationExtent.swift` | The one mapping between the scroller and the conversation: the document's own height, the heights measured before paragraphs left it, estimated lines for the rest and for the rows missing at each joint; a change is summed again from its first paragraph only |

public enum TranscriptConversationPlace: Equatable, Sendable {
    case document(top: CGFloat)
    case paragraph(Int, part: CGFloat)
    case unread(row: Int)
    case end
}

struct TranscriptConversationExtent {
    struct Window {
        var held: Range<Int>
        var height: CGFloat
    }

    struct Heights {
        var above: CGFloat
        var document: CGFloat
        var below: CGFloat
        var total: CGFloat { above + document + below }
    }

    private var joints: [(at: Int, joint: TranscriptJoint)] = []
    private var measured: [CGFloat?] = []
    private var lines: [Int] = [0]
    private var known = TranscriptMeasuredSums()
    private var rowStarts: [Int] = []
    private var settled: Int { lines.count - 1 }

    mutating func replace(_ edits: [TranscriptParagraphEdit], joints: [(at: Int, joint: TranscriptJoint)]) {
        for edit in edits.reversed() {
            measured.replaceSubrange(edit.start..<(edit.start + edit.removed), with: repeatElement(nil, count: edit.inserted.count))
        }
        self.joints = joints
        if let first = edits.first?.start { change(from: first) }
    }

    mutating func measure(_ position: Int, height: CGFloat) {
        guard measured.indices.contains(position) else { return }
        let before = measured[position]
        measured[position] = height
        guard position < settled else { return }
        let cost = lines[position + 1] - lines[position]
        guard cost > 0 else { return }
        known.add(.init(height: height - (before ?? 0), lines: before == nil ? cost : 0), at: position)
    }

    mutating func forgetMeasures() {
        measured = Array(repeating: nil, count: measured.count)
        known.clear()
    }

    mutating func change(from position: Int) {
        guard position < settled else { return }
        lines.removeSubrange((position + 1)...)
        known.cut(to: position)
        while let last = rowStarts.last, last >= position { rowStarts.removeLast() }
    }

    mutating func settle(_ paragraphs: [TranscriptRenderedParagraph], open: Set<String>) {
        for position in settled..<paragraphs.count {
            let block = paragraphs[position].block
            if position == 0 || paragraphs[position - 1].block.messageID != block.messageID { rowStarts.append(position) }
            let cost = TranscriptStretch.lines(block, open: open)
            lines.append(lines[position] + cost)
            if cost > 0, let seen = measured[position] { known.append(.init(height: seen, lines: cost)) } else { known.append(.init()) }
        }
    }

    func heights(_ window: Window) -> Heights {
        let unit = lineHeight(window), row = rowHeight(unit), held = window.held
        let missingAbove = joints.lazy.filter { $0.at <= held.lowerBound }.reduce(0) { $0 + $1.joint.rows }
        let missing = joints.reduce(0) { $0 + $1.joint.rows }
        return Heights(above: height(0..<held.lowerBound, unit: unit) + CGFloat(missingAbove) * row, document: window.height,
                       below: height(held.upperBound..<settled, unit: unit) + CGFloat(missing - missingAbove) * row)
    }

    func reading(top: CGFloat, viewport: CGFloat, in window: Window) -> (value: Double, proportion: CGFloat) {
        let heights = self.heights(window)
        let travel = heights.total - viewport
        guard viewport > 0, travel > 0 else { return (0, 1) }
        return (Double(min(1, max(0, (heights.above + top) / travel))), viewport / heights.total)
    }

    func place(at value: Double, viewport: CGFloat, in window: Window) -> TranscriptConversationPlace {
        guard value < 1 else { return .end }
        let heights = self.heights(window), unit = lineHeight(window), held = window.held
        let y = CGFloat(max(0, value)) * max(0, heights.total - viewport)
        if y < heights.above { return place(at: y, in: 0..<held.lowerBound, unit: unit, joints: joints.filter { $0.at <= held.lowerBound }) }
        let past = y - heights.above - heights.document
        if past < 0 || heights.below == 0 { return .document(top: y - heights.above) }
        return place(at: past, in: held.upperBound..<settled, unit: unit, joints: joints.filter { $0.at > held.lowerBound })
    }

    private func place(at y: CGFloat, in range: Range<Int>, unit: CGFloat, joints: [(at: Int, joint: TranscriptJoint)]) -> TranscriptConversationPlace {
        let row = rowHeight(unit)
        var y = y, start = range.lowerBound
        for (at, joint) in joints {
            let own = height(start..<at, unit: unit)
            if y < own { return paragraph(at: y, in: start..<at, unit: unit) }
            y -= own
            let missing = CGFloat(joint.rows) * row
            if y < missing { return .unread(row: joint.start + min(joint.rows - 1, Int(y / missing * CGFloat(joint.rows)))) }
            (y, start) = (y - missing, at)
        }
        let first = min(start, range.upperBound - 1)
        guard first >= range.lowerBound else { return joints.last.map { .unread(row: $0.joint.start + $0.joint.rows - 1) } ?? .end }
        return paragraph(at: y, in: first..<range.upperBound, unit: unit)
    }

    private func rowHeight(_ unit: CGFloat) -> CGFloat {
        rowStarts.isEmpty ? 0 : CGFloat(lines[settled]) / CGFloat(rowStarts.count) * unit
    }

    private func lineHeight(_ window: Window) -> CGFloat {
        let held = window.held
        let above = known.first(held.lowerBound), through = known.first(held.upperBound), all = known.first(settled)
        let outsideLines = above.lines + all.lines - through.lines
        return (above.height + all.height - through.height + window.height)
            / CGFloat(max(1, outsideLines + lines[held.upperBound] - lines[held.lowerBound]))
    }

    private func height(_ range: Range<Int>, unit: CGFloat) -> CGFloat {
        let from = known.first(range.lowerBound), to = known.first(range.upperBound)
        let guessed = (lines[range.upperBound] - lines[range.lowerBound]) - (to.lines - from.lines)
        return to.height - from.height + CGFloat(guessed) * unit
    }

    private func paragraph(at y: CGFloat, in range: Range<Int>, unit: CGFloat) -> TranscriptConversationPlace {
        var low = range.lowerBound, high = range.upperBound - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if height(range.lowerBound..<middle, unit: unit) <= y { low = middle } else { high = middle - 1 }
        }
        let own = height(low..<(low + 1), unit: unit)
        let into = y - height(range.lowerBound..<low, unit: unit)
        return .paragraph(low, part: own > 0 ? min(1, max(0, into / own)) : 0)
    }
}
