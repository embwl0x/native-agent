import CoreGraphics
import QuartzCore
import ObjectiveC
import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Ink.swift` | The growing edge on Mac and phone, paced in sight or while followed. A continuing paragraph takes its new source and ink together. Packets and frames splice from the first changed character or attribute, leaving the visible prefix in place. |

extension TranscriptReaderCore {
    struct NativeParagraph {
        private enum Ink {
            case uniform(String, AttributeContainer, AttributedString, [NSAttributedString.Key: Any])
            case styled(NSAttributedString)
        }

        private var ink: Ink
        let separator: NSAttributedString
        let hidden: NSAttributedString

        init(body: NSAttributedString, separator: NSAttributedString, prepared: TranscriptRenderedParagraph? = nil) {
            if let prepared, let text = prepared.rendered, body.length > 0, prepared.body.runs.count == 1,
               let run = prepared.body.runs.first, case .reply = prepared.block.kind {
                ink = unsafe (.uniform(text, run.attributes, prepared.separator, body.attributes(at: 0, effectiveRange: nil)))
            } else {
                ink = .styled(body)
            }
            self.separator = separator
            var attributes = unsafe separator.length > 0 ? separator.attributes(at: 0, effectiveRange: nil) : [:]
            attributes[TranscriptKey.liveHidden] = NSNumber(value: true)
            hidden = NSAttributedString(string: " ", attributes: attributes)
        }

        func continuing(_ paragraph: TranscriptRenderedParagraph) -> NativeParagraph? {
            guard case .uniform(_, let style, let end, let attributes) = ink,
                  case .reply = paragraph.block.kind, let text = paragraph.rendered,
                  paragraph.separator == end, paragraph.body.runs.count == 1,
                  paragraph.body.runs.first?.attributes == style else { return nil }
            var next = self
            next.ink = .uniform(text, style, end, attributes)
            return next
        }

        var length: Int {
            switch ink {
            case .uniform(let text, _, _, _): text.utf16.count
            case .styled(let body): body.length
            }
        }

        private var string: String {
            switch ink {
            case .uniform(let text, _, _, _): text
            case .styled(let body): body.string
            }
        }

        var body: NSAttributedString { slice(NSRange(location: 0, length: length)) }

        func slice(_ range: NSRange) -> NSAttributedString {
            switch ink {
            case .uniform(let text, _, _, let attributes):
                let from = String.Index(utf16Offset: range.location, in: text)
                let to = String.Index(utf16Offset: NSMaxRange(range), in: text)
                return NSAttributedString(string: String(text[from..<to]), attributes: attributes)
            case .styled(let body):
                return range.length == body.length ? body : body.attributedSubstring(from: range)
            }
        }

        func styled(_ style: NSParagraphStyle) -> NativeParagraph {
            func restyled(_ text: NSAttributedString) -> NSAttributedString {
                let out = NSMutableAttributedString(attributedString: text)
                TranscriptRenderer.refit(out, range: NSRange(location: 0, length: out.length), to: style)
                return out
            }
            return NativeParagraph(body: restyled(body), separator: restyled(separator))
        }

        private func attributes(at position: Int, through end: inout Int) -> [NSAttributedString.Key: Any] {
            switch ink {
            case .uniform(_, _, _, let attributes): return attributes
            case .styled(let body):
                var run = NSRange()
                let attributes = unsafe body.attributes(at: position, effectiveRange: &run)
                end = min(end, NSMaxRange(run))
                return attributes
            }
        }

        func unchanged(from old: NativeParagraph, through limit: Int) -> Int {
            var prefix = 0
            if case .uniform(_, let style, _, _) = ink, case .uniform(_, let previous, _, _) = old.ink, style == previous {
                prefix = limit
            }
            while prefix < limit {
                var end = limit
                let before = old.attributes(at: prefix, through: &end)
                let after = attributes(at: prefix, through: &end)
                guard (before as NSDictionary).isEqual(after as NSDictionary) else { break }
                prefix = end
            }
            guard prefix > 0 else { return 0 }
            let before = old.string, after = string
            if !before.utf16.prefix(prefix).elementsEqual(after.utf16.prefix(prefix)) {
                prefix = 0
                for (a, b) in zip(before.utf16.prefix(limit), after.utf16.prefix(limit)) {
                    guard a == b else { break }
                    prefix += 1
                }
            }
            while prefix > 0 {
                if String.Index(utf16Offset: prefix, in: before).samePosition(in: before) != nil,
                   String.Index(utf16Offset: prefix, in: after).samePosition(in: after) != nil { break }
                prefix -= 1
            }
            return prefix
        }
    }

    struct Continuation {
        let block: TranscriptBlock
        let previous: NativeParagraph
    }

    func takeContinuations(from edits: inout [TranscriptParagraphEdit], natives: [String: NativeParagraph],
                           row: String?) -> [String: Continuation] {
        guard row != nil || live != nil else { return [:] }
        var continuing: [String: Continuation] = [:]
        var structural: [TranscriptParagraphEdit] = []
        for edit in edits {
            var from = edit.start, inserted = 0
            let end = edit.start + edit.removed
            func close(at position: Int, before next: Int) {
                if position > from || next > inserted {
                    structural.append(TranscriptParagraphEdit(start: from, removed: position - from,
                        inserted: Array(edit.inserted[inserted..<next])))
                }
            }
            for (offset, paragraph) in edit.inserted.enumerated() {
                let block = paragraph.block
                guard block.messageID == row || block.messageID == live?.messageID,
                      let position = index[block.id], position >= from, position < end else { continue }
                switch block.kind {
                case .reply, .heading, .quote, .listItem, .code: break
                default: continue
                }
                let old = shown.blocks[position]
                guard old.messageID == block.messageID, old.role == block.role, old.foldGroup == block.foldGroup,
                      TranscriptParagraph(old.kind) == TranscriptParagraph(block.kind),
                      let previous = native[block.id], let next = natives[block.id],
                      previous.separator.isEqual(to: next.separator) else { continue }
                close(at: position, before: offset)
                continuing[block.id] = Continuation(block: block, previous: previous)
                from = position + 1
                inserted = offset + 1
            }
            close(at: end, before: edit.inserted.count)
        }
        edits = structural
        return continuing
    }

    struct RevealChange {
        let position: Int
        let range: NSRange
        let replacement: NSAttributedString
        let length: Int
        let hidden: Bool
        let rewrites: Bool
    }

    @MainActor
    public final class Live {
        private(set) var line: TranscriptLiveLine
        public var messageID: String { line.rowID }
        public var target: String { line.text }
        var pacer = ChatStreamPacer()
        private(set) var glyphs = ""
        private(set) var positions: [String: Int] = [:]
        var revealed = 0
        var cursor = (part: 0, cut: 0)

        init(_ line: TranscriptLiveLine) {
            self.line = TranscriptLiveLine(rowID: line.rowID, text: "", streaming: line.streaming)
        }

        func retarget(_ next: TranscriptLiveLine, includingThings: Bool, affected: inout Set<String>) {
            var kept = 0, limit = min(line.parts.count, next.parts.count)
            while kept < limit {
                let mid = kept + (limit - kept) / 2
                if line.parts[mid] === next.parts[mid] { kept = mid + 1 } else { limit = mid }
            }
            for part in line.parts.dropFirst(kept) {
                if positions.removeValue(forKey: part.id) != nil { affected.insert(part.id) }
            }
            var suffix = ""
            let base = kept > 0 ? line.parts[kept - 1].end : 0
            for i in kept..<next.parts.count {
                let part = next.parts[i]
                if let text = part.glyphs {
                    if part.base > base + suffix.utf8.count { suffix += "\n\n" }
                    suffix += text
                } else if !includingThings || part.cuts.isEmpty { continue }
                positions[part.id] = i
                affected.insert(part.id)
            }
            line = next
            let old = glyphs.utf8.count - base
            let from = glyphs.utf8.index(glyphs.startIndex, offsetBy: base)
            if suffix.utf8.starts(with: glyphs.utf8[from...]),
               let end = suffix.utf8.index(suffix.startIndex, offsetBy: old).samePosition(in: suffix) {
                glyphs.append(contentsOf: suffix[end...])
            } else {
                glyphs.replaceSubrange(from..., with: suffix)
                revealed = glyphs.utf8.count
                pacer = ChatStreamPacer(shown: revealed)
            }
        }

        func seek() {
            var low = 0, high = line.parts.count
            while low < high {
                let mid = low + (high - low) / 2
                if line.parts[mid].end <= revealed { low = mid + 1 } else { high = mid }
            }
            cursor = (low, low < line.parts.count ? line.parts[low].firstCut(after: revealed) : 0)
        }

        func part(_ id: String) -> TranscriptLiveLine.Part? { positions[id].map { line.parts[$0] } }

        func crossed(through end: Int) -> [String: Int] {
            var lengths: [String: Int] = [:]
            while cursor.part < line.parts.count {
                let part = line.parts[cursor.part]
                guard part.base <= end else { break }
                if positions[part.id] != nil {
                    let first = cursor.cut
                    while cursor.cut < part.cuts.count, part.base + part.cuts[cursor.cut].utf8End <= end { cursor.cut += 1 }
                    if cursor.cut > first { lengths[part.id] = part.cuts[cursor.cut - 1].utf16End }
                    if cursor.cut < part.cuts.count { break }
                }
                cursor = (cursor.part + 1, 0)
            }
            return lengths
        }
    }

    func takeLive(_ incoming: TranscriptLiveLine?) -> Set<String> {
        var affected = Set<String>()
        let fresh = live?.messageID != incoming?.rowID
        if fresh, let live { affected.formUnion(live.positions.keys) }
        guard let line = incoming else { live = nil; stopLink(); return affected }
        if fresh { live = Live(line) }
        guard let live else { return affected }
        let empty = live.glyphs.isEmpty, shown = live.revealed
        live.retarget(line, includingThings: rules.arrival != nil, affected: &affected)
        if fresh, line.rowID == revealedRow { live.revealed = live.glyphs.utf8.count }
        if empty, line.streaming, !live.glyphs.isEmpty,
           !fresh || rules.arrival == nil || (version > 0 && !knowsMessage(line.rowID)) {
            layFromFirstWord(live)
        }
        live.seek()
        if !line.streaming || !pacesWords { catchUp() }
        if live.revealed != shown { affected.formUnion(live.positions.keys) }
        return affected
    }

    private func layFromFirstWord(_ live: Live) {
        live.pacer = rules.arrival == nil ? ChatStreamPacer() : ChatStreamPacer(shown: 0)
        live.revealed = advance(live)
    }

    private func advance(_ live: Live) -> Int {
        let now = CACurrentMediaTime()
        return rules.arrival.map { live.pacer.advance(live.glyphs, now: now, maxLagBytes: rules.maxLagBytes, arrival: $0) }
            ?? live.pacer.advance(live.glyphs, now: now, maxLagBytes: rules.maxLagBytes)
    }

    private func catchUp() {
        guard let live else { return }
        live.revealed = live.glyphs.utf8.count
        live.pacer = ChatStreamPacer(shown: live.revealed)
        live.cursor = (live.line.parts.count, 0)
    }

    func paceLive() {
        guard let live else { return }
        guard live.revealed < live.glyphs.utf8.count else {
            stopLink()
            if !live.line.streaming {
                self.live = nil
                revealedRow = live.messageID
                didReveal(row: live.messageID)
            }
            return
        }
        guard link == nil, let link = displayLink(target: self, selector: #selector(tick(_:))) else { return }
        if let frames = rules.arrival?.frames {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: frames / 2, maximum: frames, preferred: frames)
        }
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let live, pacesWords else { return finishReveal() }
        let end = advance(live)
        guard end != live.revealed else { return }
        let crossed = live.crossed(through: end)
        live.revealed = end
        let remaining = end == live.glyphs.utf8.count ? hiddenLive : []
        together { reveal(revealChanges(including: remaining, crossed: crossed)) }
        paceLive()
    }

    public func finishReveal() {
        guard link != nil else { return }
        stopLink()
        catchUp()
        together { reveal(revealChanges()) }
    }

    public func stopLink() {
        link?.invalidate()
        link = nil
    }

    func visibleLength(_ blockID: String, _ paragraph: NativeParagraph) -> Int? {
        guard let live, let part = live.part(blockID) else { return paragraph.length }
        if live.revealed >= live.glyphs.utf8.count { return paragraph.length }
        let count = part.firstCut(after: live.revealed)
        guard count > 0 else { return nil }
        return min(paragraph.length, part.cuts[count - 1].utf16End)
    }

    func visible(_ blockID: String, _ paragraph: NativeParagraph) -> NSAttributedString {
        guard let length = visibleLength(blockID, paragraph) else { return paragraph.hidden }
        return paragraph.slice(NSRange(location: 0, length: length))
    }

    func revealChanges(including previousKeys: Set<String>? = nil, continuing: [String: Continuation] = [:],
                       crossed: [String: Int]? = nil) -> [RevealChange] {
        var keys = previousKeys ?? []
        if let crossed { keys.formUnion(crossed.keys) }
        else if previousKeys == nil {
            keys = hiddenLive
            if let live { keys.formUnion(live.positions.keys) }
        }
        keys.formUnion(continuing.keys)
        var changes: [RevealChange] = []
        for key in keys {
            guard let position = index[key], let paragraph = native[key] else { continue }
            let visible: Int?
            if let length = crossed?[key] { visible = min(length, paragraph.length) }
            else { visible = visibleLength(key, paragraph) }
            let wasHidden = hiddenLive.contains(key)
            let oldLength = lengths[position]
            if visible == nil && wasHidden { continue }
            let length = visible ?? paragraph.hidden.length
            var prefix = 0
            if !wasHidden, visible != nil {
                prefix = min(oldLength, length)
                if let old = continuing[key]?.previous { prefix = paragraph.unchanged(from: old, through: prefix) }
                guard prefix != oldLength || prefix != length else { continue }
            }
            let range = NSRange(location: start(position) + prefix, length: oldLength - prefix)
            let replacement = visible == nil ? paragraph.hidden : paragraph.slice(NSRange(location: prefix, length: length - prefix))
            changes.append(RevealChange(position: position, range: range, replacement: replacement, length: length,
                                        hidden: visible == nil, rewrites: !wasHidden && prefix < oldLength))
        }
        changes.sort { $0.position < $1.position }
        return changes
    }

    func reveal(_ changes: [RevealChange]) {
        guard let first = changes.first else { return }
        words(from: first.position)
        if !following || holdsScroll,
           changes.contains(where: \.rewrites) || (first.position + 1 < lengths.count && first.position < (standingPlace()?.block ?? 0)) {
            keepingPlace(editStart: first.position, removed: 0, inserted: 0) {
                content.performEditingTransaction { splice(changes) }
            }
            return
        }
        moving {
            let splice = { self.content.performEditingTransaction { self.splice(changes) } }
            guard !following || holdsScroll else { return keepingEnd(splice) }
            let top = readingTop
            splice()
            guard !pendingOpen else { return }
            willRestorePlace()
            if top != readingTop { shiftScroll(by: top - readingTop) }
        }
        if pendingOpen { open() }
        didMove()
    }

    var pacesWords: Bool {
        guard !revealsAtOnce, let live, !live.positions.isEmpty, let bottom = revealBottom, bottom > readingTop else { return false }
        if following, !holdsScroll { return true }
        guard holdsEnd, let viewport = layout.textViewportLayoutController.viewportRange,
              let edge = live.line.parts.prefix(live.cursor.part + 1).reversed().lazy.compactMap({ part in
                  live.positions[part.id] != nil && !self.hiddenLive.contains(part.id) ? self.index[part.id] : nil
              }).first,
              lengths[edge] > 0, let location = location(at: start(edge) + lengths[edge] - 1),
              location.compare(viewport.location) != .orderedAscending,
              location.compare(viewport.endLocation) == .orderedAscending else { return false }
        var seen = false
        _ = layout.enumerateTextLayoutFragments(from: location, options: []) { fragment in
            guard fragment.state == .layoutAvailable, fragment.rangeInElement.location.compare(location) != .orderedDescending,
                  let line = fragment.textLineFragments.last else { return false }
            let y = fragment.layoutFragmentFrame.minY + self.textOrigin.y
            seen = y + line.typographicBounds.maxY > self.readingTop && y + line.typographicBounds.minY < bottom
            return false
        }
        return seen
    }
}
