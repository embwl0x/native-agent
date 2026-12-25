import AppKit
import NativeAgentShared
// Blueprint: | `TranscriptDocumentController+Text.swift` | What the transcript's text view asks its document: where a pressed link goes (its own ones to a held place, a fold, the row some words stand for, a changed thing or its taking back, the rest to the Mac), and which words writing tools leave alone |

extension TranscriptDocumentController: NSTextViewDelegate {
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let message = TranscriptOwnLink.hand.id(link) {
            goToSent(message)
            return true
        }
        if let id = TranscriptOwnLink.open.id(link) {
            toggleOpenWords(id, atCharacter: charIndex)
            return true
        }
        if TranscriptOwnLink.takeBack.id(link) != nil {
            takeBack(atCharacter: charIndex)
            return true
        }
        if let place = TranscriptOwnLink.place.id(link) {
            go(to: place)
            return true
        }
        guard let group = TranscriptOwnLink.fold.id(link) else {
            guard let url = link as? URL ?? (link as? String).flatMap({ URL(string: $0) }) else { return false }
            do { try MacOpening.open(url) } catch { showToast(error.localizedDescription) }
            return true
        }
        setFold(group, open: !folds.openFolds.contains(group))
        return true
    }

    func textView(_ textView: NSTextView, writingToolsIgnoredRangesInEnclosingRange enclosingRange: NSRange) -> [NSValue] {
        let range = NSIntersectionRange(enclosingRange, NSRange(location: 0, length: storage.length))
        let prose: Set<String> = [TranscriptParagraph.user.rawValue, TranscriptParagraph.reply.rawValue, TranscriptParagraph.heading.rawValue,
                                  TranscriptParagraph.quote.rawValue, TranscriptParagraph.listItem.rawValue]
        var ignored: [NSValue] = []
        storage.enumerateAttribute(TranscriptKey.kind, in: range) { value, run, _ in
            if let kind = value as? String, !prose.contains(kind) { ignored.append(NSValue(range: run)) }
        }
        return ignored
    }
}
