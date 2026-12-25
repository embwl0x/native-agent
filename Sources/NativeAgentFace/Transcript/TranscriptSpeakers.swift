import AppKit
import Foundation
import NativeAgentShared
// Blueprint: | `TranscriptSpeakers.swift` | Who said each message of the transcript, for VoiceOver: the name said as reading reaches the message's first words, each message a heading that begins with it, the first laid line or readable attachment of an answer opened by its message id, and the rotors that go from message to message, through the user's own, and through what waits on them. A step, a quiet line and a time are no message |

@MainActor
final class TranscriptSpeakers: NSObject, NSAccessibilityCustomRotorItemSearchDelegate {
    struct Stop {
        var range: NSRange
        var label: String
    }

    private enum Kind { case headings, messages, own, waiting }
    private weak var controller: TranscriptDocumentController?
    private var kinds: [(rotor: NSAccessibilityCustomRotor, kind: Kind)] = []

    init(_ controller: TranscriptDocumentController) {
        self.controller = controller
        super.init()
        kinds = [(.init(rotorType: .heading, itemSearchDelegate: self), .headings),
                 (.init(label: "Messages", itemSearchDelegate: self), .messages),
                 (.init(label: "Your messages", itemSearchDelegate: self), .own),
                 (.init(label: "Waiting on you", itemSearchDelegate: self), .waiting)]
    }

    var rotors: [NSAccessibilityCustomRotor] { kinds.map(\.rotor) }

    func rotor(_ rotor: NSAccessibilityCustomRotor,
               resultFor searchParameters: NSAccessibilityCustomRotor.SearchParameters) -> NSAccessibilityCustomRotor.ItemResult? {
        guard let controller, let kind = kinds.first(where: { $0.rotor === rotor })?.kind else { return nil }
        let sought = searchParameters.filterString
        let stops = stops(kind, in: controller).filter { sought.isEmpty || $0.label.localizedStandardContains(sought) }
        let from = searchParameters.currentItem.map(\.targetRange.location).flatMap { $0 == NSNotFound ? nil : $0 }
        let found: Stop? = switch searchParameters.searchDirection {
        case .previous: stops.last { stop in from.map { stop.range.location < $0 } ?? true }
        default: stops.first { stop in from.map { stop.range.location > $0 } ?? true }
        }
        guard let found else { return nil }
        let result = NSAccessibilityCustomRotor.ItemResult(targetElement: controller.textView)
        result.targetRange = found.range
        result.customLabel = found.label
        return result
    }

    private func stops(_ kind: Kind, in controller: TranscriptDocumentController) -> [Stop] {
        switch kind {
        case .headings: (controller.spokenMessages().map(\.stop) + controller.spokenHeadings()).sorted { $0.range.location < $1.range.location }
        case .messages: controller.spokenMessages().map(\.stop)
        case .own: controller.spokenMessages().filter(\.isOwn).map(\.stop)
        case .waiting: controller.spokenWaiting()
        }
    }
}

extension TranscriptDocumentController {
    struct SpokenMessage {
        var stop: TranscriptSpeakers.Stop
        var speaker: String
        var isOwn: Bool
    }

    func readable(_ position: Int) -> Bool {
        let block = shown.blocks[position]
        guard block.foldGroup == nil, !hiddenLive.contains(block.id), lengths[position] > 0 else { return false }
        switch block.kind {
        case .gap, .hand, .change, .foldHeadline, .foldDetail: return false
        case .user, .reply, .heading, .quote, .listItem, .code, .attachment: return true
        }
    }

    func spokenMessages(in part: NSRange? = nil, only id: String? = nil) -> [SpokenMessage] {
        let blocks = shown.blocks
        var said: [SpokenMessage] = [], first = 0
        while first < blocks.count {
            var last = first
            while last + 1 < blocks.count, blocks[last + 1].messageID == blocks[first].messageID { last += 1 }
            defer { first = last + 1 }
            guard id == nil || id == blocks[first].messageID, ["user", "assistant"].contains(blocks[first].role) else { continue }
            var begin: Int?
            for position in first...last where readable(position) {
                if case .attachment = blocks[position].kind {
                    if begin == nil { begin = position }
                } else {
                    begin = position
                    break
                }
            }
            guard let begin else { continue }
            guard part.map({ NSLocationInRange(start(begin), $0) }) ?? true else { continue }
            let (speaker, isOwn) = speaker(of: blocks[first...last])
            let range = NSRange(location: start(begin), length: start(last) + lengths[last] - start(begin))
            said.append(SpokenMessage(stop: .init(range: range, label: [speaker, opening(of: range)].compactMap(\.self).joined(separator: ": ")),
                                      speaker: speaker ?? "", isOwn: isOwn))
        }
        return said
    }

    func readAnswer(_ asked: TranscriptReveal) {
        guard let message = spokenMessages(only: asked.message).first,
              let position = block(atCharacter: message.stop.range.location), shown.blocks.indices.contains(position),
              shown.blocks[position].role == "assistant", !hiddenLive.contains(shown.blocks[position].id),
              message.stop.range.length > 0, let start = location(at: message.stop.range.location) else {
            if held?.live?.id == asked.message { pendingReveal = asked }
            else { showToast("I couldn’t find the start of that answer.") }
            return
        }
        layout.ensureLayout(for: NSTextRange(location: start))
        guard let fragment = layout.textLayoutFragment(for: start), let window = textView.window else {
            pendingReveal = asked
            return
        }
        let line = fragment.textLineFragments.first
        let length = min(message.stop.range.length, max(1, line?.characterRange.length ?? 1))
        let opening = NSRange(location: message.stop.range.location, length: length)
        let top = fragment.layoutFragmentFrame.minY + (line?.typographicBounds.minY ?? 0) + textView.textContainerOrigin.y
        handle?.above.land()
        readerMove { shiftScroll(by: top - readingTop) }
        guard window.makeFirstResponder(textView) else {
            showToast("I couldn’t move the reading cursor to that answer.")
            return
        }
        userSelects(byPerson: false) { textView.setSelectedRange(opening) }
        enteredReply(at: opening.location, opening: true)
        if enteredLiveTurn != nil { openedLine = opening }
        NSAccessibility.post(element: textView, notification: .focusedUIElementChanged)
    }

    func spokenHeadings() -> [TranscriptSpeakers.Stop] {
        shown.blocks.indices.compactMap { position in
            guard case .heading = shown.blocks[position].kind else { return nil }
            return stop(at: position)
        }
    }

    func spokenWaiting() -> [TranscriptSpeakers.Stop] {
        shown.blocks.indices.flatMap { position -> [TranscriptSpeakers.Stop] in
            let block = shown.blocks[position]
            switch block.kind {
            case .attachment(.approval):
                let thing = data.things[block.id]
                return [stop(at: position, saying: thing?.card?.sections.first?.rows.first?.title ?? thing?.title)]
            case .attachment(.card):
                guard let thing = data.things[block.id],
                      thing.card?.sections.contains(where: { $0.rows.contains { $0.actions?.isEmpty == false } }) == true else { return [] }
                return [stop(at: position, saying: thing.title)]
            default:
                var marks = OpenWords.marks(in: block).filter(\.waits), stops: [TranscriptSpeakers.Stop] = []
                let whole = stop(at: position).range
                guard !marks.isEmpty, NSMaxRange(whole) <= storage.length else { return [] }
                storage.enumerateAttribute(.link, in: whole) { value, run, _ in
                    guard let id = value.flatMap({ TranscriptOwnLink.open.id($0) }), let index = marks.firstIndex(where: { $0.id == id }) else { return }
                    stops.append(.init(range: run, label: marks.remove(at: index).says))
                }
                return stops
            }
        }
    }

    private func stop(at position: Int, saying words: String? = nil) -> TranscriptSpeakers.Stop {
        let range = NSRange(location: start(position), length: lengths[position])
        return .init(range: range, label: words ?? opening(of: range) ?? "")
    }

    private func speaker(of blocks: ArraySlice<TranscriptBlock>) -> (name: String?, isOwn: Bool) {
        guard blocks.first?.role == "user" else { return (appModel?.agentDisplayName ?? "Agent", false) }
        for block in blocks {
            switch block.kind {
            case .user(_, let tag?, _): return tag.automated ? (tag.label, false) : ("You, " + tag.label, true)
            case .reply, .heading, .quote, .listItem, .code, .attachment(.envelope), .attachment(.table):
                return (block.source.isEmpty ? nil : held?.contactName, false)
            default: continue
            }
        }
        return ("You", true)
    }

    private func opening(of range: NSRange) -> String? {
        let part = NSRange(location: range.location, length: min(range.length, 160))
        guard part.length > 0, NSMaxRange(part) <= storage.length else { return nil }
        let text = storage.string as NSString
        let words = text.substring(with: text.rangeOfComposedCharacterSequences(for: part))
            .replacingOccurrences(of: "\u{FFFC}", with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return words.isEmpty ? nil : words
    }

    func naming(_ words: NSAttributedString, in range: NSRange) -> NSAttributedString {
        let messages = spokenMessages(in: range).filter { !$0.speaker.isEmpty && $0.stop.range.location - range.location < words.length }
        guard !messages.isEmpty else { return words }
        let named = NSMutableAttributedString(attributedString: words)
        for message in messages {
            let annotation: [NSAccessibility.AnnotationAttributeKey: Any] = [
                .label: message.speaker, .location: NSAccessibilityAnnotationPosition.start.rawValue,
            ]
            named.addAttribute(.accessibilityAnnotationTextAttribute, value: [annotation],
                               range: NSRange(location: message.stop.range.location - range.location, length: 1))
        }
        return named
    }
}
