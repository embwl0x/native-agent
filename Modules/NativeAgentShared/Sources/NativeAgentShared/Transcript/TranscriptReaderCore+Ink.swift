import CoreGraphics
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
                ink = .uniform(text, run.attributes, prepared.separator, body.attributes(at: 0, effectiveRange: nil))
            } else {
                ink = .styled(body)
            }
            self.separator = separator
            var attributes = separator.length > 0 ? separator.attributes(at: 0, effectiveRange: nil) : [:]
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
                let attributes = body.attributes(at: position, effectiveRange: &run)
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

    func revealChanges(including previousKeys: Set<String> = [], continuing: [String: Continuation] = [:]) -> [RevealChange] {
        var keys = previousKeys.union(hiddenLive)
        keys.formUnion(continuing.keys)
        if let live { keys.formUnion(live.cuts.keys) }
        var changes: [RevealChange] = []
        for key in keys {
            guard let position = index[key], let paragraph = native[key] else { continue }
            let visible = visibleLength(key, paragraph), wasHidden = hiddenLive.contains(key)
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
            let top = readingTop
            content.performEditingTransaction { splice(changes) }
            guard !pendingOpen else { return }
            if following && !holdsScroll {
                landAtEnd()
            } else {
                willRestorePlace()
                if top != readingTop { shiftScroll(by: top - readingTop) }
            }
        }
        if pendingOpen { open() }
        didMove()
    }

    var pacesWords: Bool {
        guard !revealsAtOnce, let live, !live.cuts.isEmpty, let bottom = revealBottom, bottom > readingTop else { return false }
        if following, !holdsScroll { return true }
        guard holdsEnd, let viewport = layout.textViewportLayoutController.viewportRange,
              let edge = live.cuts.keys.compactMap({ hiddenLive.contains($0) ? nil : index[$0] }).max(),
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
