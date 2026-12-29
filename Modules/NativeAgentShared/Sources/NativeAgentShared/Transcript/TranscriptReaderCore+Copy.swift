import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Copy.swift` | Visible selection, its block endpoints and Markdown copy projection, without the line of what the user held over a message |

extension TranscriptReaderCore {
    public func selectable(_ position: Int) -> Bool {
        let block = shown.blocks[position]
        switch block.kind {
        case .gap, .hand: return false
        default: return !hiddenLive.contains(block.id) && block.foldGroup.map { folds.openFolds.contains($0) } != false
        }
    }

    public func edges(of range: NSRange) -> (start: InHand.Place, end: InHand.Place, first: Int, last: Int)? {
        let starts = starts(), limit = NSMaxRange(range)
        guard range.length > 0, var last = section(atCharacter: limit - 1), var first = section(atCharacter: range.location) else { return nil }
        while first <= last, !selectable(first) || range.location >= starts[first] + lengths[first] { first += 1 }
        while last >= first, !selectable(last) { last -= 1 }
        guard first <= last else { return nil }
        return (InHand.Place(block: shown.blocks[first].id, offset: max(0, range.location - starts[first])),
                InHand.Place(block: shown.blocks[last].id, offset: min(lengths[last], limit - starts[last])), first, last)
    }

    public func selection(_ range: NSRange, inAnswer answer: String? = nil) -> InHand? {
        guard let edges = edges(of: range) else { return nil }
        if let answer {
            guard shown.blocks[edges.first...edges.last].allSatisfy({ block in
                block.messageID == answer && block.isAnswerText && (block.foldGroup.map { folds.openFolds.contains($0) } != false)
            }) else { return nil }
        }
        let string = storage.string as NSString
        var words = "", length = InHand.carryLimit + 1
        while true {
            let read = length < range.length ? NSIntersectionRange(range, string.rangeOfComposedCharacterSequences(
                for: NSRange(location: range.location, length: length))) : range
            words = text(for: [read], markdown: false) ?? ""
            if read.length == range.length || words.count > InHand.carryLimit { break }
            length *= 2
        }
        guard words.contains(where: { !$0.isWhitespace }) else { return nil }
        return InHand(.words, line: words, message: shown.blocks[edges.first].messageID, through: shown.blocks[edges.last].messageID,
                      start: edges.start, end: edges.end, words: words)
    }

    private func source(for block: TranscriptBlock, visibleLength: Int) -> String {
        guard let live, let cuts = live.part(block.id)?.cuts, let last = cuts.last,
              visibleLength < last.utf16End else { return block.source }
        guard let cut = cuts.last(where: { $0.utf16End <= visibleLength }) else { return "" }
        let utf8 = block.source.utf8
        return String(block.source[..<utf8.index(utf8.startIndex, offsetBy: min(max(0, cut.markdownEnd), utf8.count))])
    }

    public func text(for ranges: [NSRange], markdown: Bool) -> String? {
        let string = storage.string as NSString
        var parts: [String] = []
        var lastMessage: String?
        for range in ranges where range.length > 0 {
            guard let first = section(atCharacter: range.location), lengths.indices.contains(first) else { continue }
            let end = min(NSMaxRange(range), string.length)
            for position in first..<lengths.count {
                let body = NSRange(location: start(position), length: lengths[position])
                if body.location >= end { break }
                let selected = NSIntersectionRange(body, range)
                guard selected.length > 0 else { continue }
                let block = shown.blocks[position]
                if hiddenLive.contains(block.id) { continue }
                if case .hand = block.kind { continue }
                if let group = block.foldGroup, !folds.openFolds.contains(group) { continue }
                var isAttachment = false
                if case .attachment = block.kind { isAttachment = true }
                let whole = selected.length == body.length
                let text = isAttachment || (markdown && whole) ? source(for: block, visibleLength: body.length) : block.copyText(string, selected)
                if rules.copySkipsEmptyParagraphs, text.isEmpty { continue }
                parts.append(block.separator(after: lastMessage) + text)
                lastMessage = block.messageID
            }
        }
        return parts.isEmpty ? nil : parts.joined()
    }
}

extension TranscriptBlock {
    var isAnswerText: Bool {
        guard role == "assistant", !source.isEmpty else { return false }
        switch kind {
        case .reply, .heading, .quote, .listItem, .code: return true
        default: return false
        }
    }

    func separator(after previous: String?) -> String {
        guard let previous else { return "" }
        return previous == messageID && (lead == .listItem || lead == .detail) ? "\n" : "\n\n"
    }

    func copyText(_ string: NSString, _ range: NSRange) -> String {
        string.substring(with: range).replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{FFFC}", with: "")
    }
}
