import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
// Blueprint: | `TranscriptReaderCore+Copy.swift` | Visible selection and Markdown copy projection |

extension TranscriptReaderCore {
    private func source(for block: TranscriptBlock, visibleLength: Int) -> String {
        guard let live, let cuts = live.cuts[block.id], let last = cuts.last,
              visibleLength < last.utf16End else { return block.source }
        guard let cut = cuts.last(where: { $0.utf16End <= visibleLength }) else { return "" }
        // A cut's markdown end falls on a character boundary of the source.
        let utf8 = block.source.utf8
        return String(block.source[..<utf8.index(utf8.startIndex, offsetBy: min(max(0, cut.markdownEnd), utf8.count))])
    }

    /// Paragraph by paragraph: a wholly selected paragraph gives its markdown source (with `markdown`), a partly selected one its
    /// selected text. Live sources stop at their visible glyphs; closed folds and unrevealed paragraphs are skipped, as they are on
    /// screen; line separators read as newlines and attachments as their source.
    public func text(for ranges: [NSRange], markdown: Bool) -> String? {
        let string = storage.string as NSString
        let separators: Set<unichar> = [0x0A, 0x0D, 0x2029]
        var parts: [String] = []
        var lastMessage: String?
        for range in ranges where range.length > 0 {
            var location = range.location
            let end = min(NSMaxRange(range), string.length)
            while location < end {
                let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
                location = NSMaxRange(paragraph)
                var body = paragraph
                while body.length > 0, separators.contains(string.character(at: NSMaxRange(body) - 1)) { body.length -= 1 }
                let selected = NSIntersectionRange(body, range)
                guard selected.length > 0,
                      let id = storage.attribute(TranscriptKey.blockID, at: paragraph.location, effectiveRange: nil) as? String,
                      let position = index[id] else { continue }
                if hiddenLive.contains(id) { continue }
                let block = shown.blocks[position]
                if let group = block.foldGroup, !folds.openFolds.contains(group) { continue }
                var isAttachment = false
                if case .attachment = block.kind { isAttachment = true }
                let whole = selected.length == body.length
                let text = isAttachment || (markdown && whole) ? source(for: block, visibleLength: body.length) : string.substring(with: selected)
                    .replacingOccurrences(of: "\u{2028}", with: "\n")
                    .replacingOccurrences(of: "\u{FFFC}", with: "")
                if rules.copySkipsEmptyParagraphs, text.isEmpty { continue }
                let tight = block.messageID == lastMessage && (block.lead == .listItem || block.lead == .detail)
                parts.append((parts.isEmpty ? "" : (tight ? "\n" : "\n\n")) + text)
                lastMessage = block.messageID
            }
        }
        return parts.isEmpty ? nil : parts.joined()
    }
}
