import CoreGraphics
import NativeAgentShared
import UIKit
// Blueprint: | `MobileTranscriptController+Hand.swift` | The phone's way from the line above a return to its ask, or above a message to what the user held: its block a third down the glass, or the row of its table that has those cells, a table seen as its chart turned back to its rows first, its fold opened, the page around the named message brought in when needed, and said when it is not among them or came from outside the conversation |

extension MobileTranscriptController {
    func goToHand(of message: String) {
        readerTookOver()
        let sent: InHand? = knownBlocks(ofMessage: message).lazy.compactMap { block in
            if case .hand(let held) = block.kind { return held }
            return nil
        }.first
        if let sent, messages[message]?.role == .assistant, let session = sent.session {
            if session != sessionKey || !show(sent) {
                PhoneRoom.shared.converse(NotifiedChat(session: session, message: sent.message))
            }
            return
        }
        if let sent, let spot = sent.spot, case .chat = spot.rendition,
           let id = sent.attachment, let session = sent.session ?? sessionKey {
            let message = MobileTranscriptRow.key(sent.message)
            Task {
                guard let file = await ConversationShelf.shared.marked(id, of: message, in: session),
                      file.made == nil || sent.made == nil || sent.made == file.made else {
                    return SystemToastCenter.shared.push(info: "I can’t find that file on the message.")
                }
                var thing = MadeThing(conversation: session, message: message, attachment: file)
                thing.made = sent.made ?? file.made
                thing.returning = spot
                PhoneRoom.shared.open(PhoneThing(.made(thing, file, shown: nil)))
            }
            return
        }
        if let sent, let spot = sent.spot {
            guard sent.page == "make", let piece = sent.madePiece, let version = Int(piece.version) else {
                return SystemToastCenter.shared.push(info: "I can’t open the copy you marked on this \(PhoneDevice.name).")
            }
            var thing = MadeThing(subject: .piece(ref: piece.reference, version: version), name: sent.line, type: "")
            thing.returning = spot
            PhoneRoom.shared.open(PhoneThing(.made(thing, nil, shown: nil)))
            return
        }
        if let sent, sent.outside {
            if let words = messages[message]?.pendingHand?.words { handle?.sharedWords = words }
            else { SystemToastCenter.shared.push(info: sent.whereOutside) }
            return
        }
        if sent?.kind == .item {
            SystemToastCenter.shared.push(info: "That is on my Desk.")
            return
        }
        guard let sent, !show(sent) else { return }
        if let sessionKey, !sent.message.isEmpty {
            handle?.go(to: MobileTranscriptRow.key(sent.message), in: sessionKey, held: sent)
        } else {
            guard !documentComplete else { return SystemToastCenter.shared.push(info: "I can’t find that here.") }
            rowWindow.destination = { [weak self] in
                guard let self, !show(sent) else { return }
                SystemToastCenter.shared.push(info: "I can’t find that here.")
            }
            withWholeDocument()
        }
    }

    private func position(of held: InHand) -> Int? {
        if let block = held.drawingBlock { return index[block] }
        if let block = held.start?.block, let position = index[block] { return position }
        if held.message.isEmpty {
            guard let pane = held.page.flatMap({ PageFaceKey.paneParts($0)?.id }) else { return nil }
            return shown.blocks.lastIndex { block in
                if case .attachment(.view(_, let view)) = block.kind { return view.pane == pane }
                return false
            }
        }
        let names: Set<String> = [held.message, MobileTranscriptRow.key(held.message)]
        let rows = shown.blocks.indices.filter { names.contains(shown.blocks[$0].messageID) }
        if let block = held.start?.block, let own = rows.first(where: { position in
            let suffix = suffix(of: shown.blocks[position])
            return !suffix.isEmpty && block.hasSuffix(suffix)
        }) { return own }
        if held.kind == .words && held.start != nil || held.kind == .row && held.point != nil { return nil }
        return rows.first { position in
            if case .hand = shown.blocks[position].kind { return false }
            return true
        }
    }

    private func suffix(of block: TranscriptBlock) -> String {
        block.id.hasPrefix(block.messageID) ? String(block.id.dropFirst(block.messageID.count)) : block.id
    }

    func show(_ held: InHand) -> Bool {
        guard !pendingOpen else { return false }
        guard let block = position(of: held).map({ shown.blocks[$0] }) else { return false }
        if let point = held.crossing, !showChange(point, in: block) {
            SystemToastCenter.shared.push(info: "I can’t match that change to this answer now.")
            return true
        }
        var tableRow: Int?
        if held.kind == .row, held.point != nil {
            guard case .attachment(.table(let table)) = block.kind, let (row, point) = table.reading(of: held) else { return false }
            tableRow = row
            if let look = handle?.tableLooks[block.id], look.attention.heldPoint != point { look.select(point) }
        } else if case .attachment(.table(let table)) = block.kind {
            tableRow = table.row(of: held)
        }
        if let group = block.foldGroup, !folds.openFolds.contains(group) { setFold(group, open: true) }
        guard let position = index[block.id] else { return false }
        let line = held.kind == .words ? held.start?.offset ?? 0 : 0
        guard line >= 0, line <= lengths[position] else { return false }
        if held.kind == .words, held.session != nil, let end = held.end {
            guard let last = shown.blocks.lastIndex(where: {
                $0.messageID == block.messageID && end.block.hasSuffix(suffix(of: $0)) && !suffix(of: $0).isEmpty
            }), position <= last, end.offset >= 0, end.offset <= lengths[last] else { return false }
            let from = start(position) + line, to = start(last) + end.offset
            guard to > from, let words = text(for: [NSRange(location: from, length: to - from)], markdown: false),
                  InHand.line(words) == held.line else { return false }
        }
        releaseLayoutPlace()
        following = false
        let third = textView.bounds.height / 3
        guard restore(Place(block: position, id: block.id, character: line, offset: third), at: position) else { return false }
        if case .attachment(.table(let table)) = block.kind, let row = tableRow, let location = location(at: start(position)),
           let frame = layout.textLayoutFragment(for: location)?.layoutFragmentFrame {
            let above = frame.height * CGFloat(row + 1) / CGFloat(table.rows.count + 1)
            guard restore(Place(block: position, id: block.id, character: 0, offset: third - above), at: position) else { return false }
        }
        moving { layout.textViewportLayoutController.layoutViewport() }
        if held.kind == .row, let look = attachments.box(block.id)?.look, look.charted {
            attachments.turns(block.id, seeking: true) { [weak self] in _ = self?.show(held) }
            look.charted = false
        }
        didMove()
        if held.crossing != nil { revealCases(block.id) }
        return true
    }
}
