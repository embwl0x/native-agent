import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `TranscriptDocumentController+Hand.swift` | What the user holds, in this document: words selected by the user's own press or key taken as the blocks and places they start and end at, as much of them as Copy gives, drawn selected again wherever those stand after a relaying, new rows or a return from out of the kept stretch, in every window that shows the conversation, and let go with the selection, on an empty press, on a press on words a hosted view draws (`TranscriptHostedWords`), or when an accepted script takes their message or the words themselves away, never because a row is only not loaded; what accessibility or the agent selects is only selected; a message, step or code block named for "Ask about this", an item of a list there its own words without their mark, drawn selected so they can be dragged out like any,, which puts the caret in this window's composer; and going to the place of what is held or was sent with a message, a Desk item to the Desk, words said in another conversation to that conversation, a made piece opened where Make is shown, and for a thing from outside only a word of where it was; and the newest words the user sent here (`lastSaid`), one still going or not sent and one from their phone, Telegram or Slack included, never what was sent for them |

extension TranscriptDocumentController {
    var sentFromHere: MessageViewpoint? {
        guard isExposed, composer != nil, let held else { return nil }
        let open = turnLineShown && turnLineReport.session == sessionID && turnLineHost?.isHiddenOrHasHiddenAncestor == false
            && (turnLineHost?.alphaValue ?? 0) > 0 ? turnLineReport.operation : nil
        return viewpoint(in: sessionID, operation: open) { id in
            guard let row = held.rows.last(where: { $0.id == id }), row.role == "assistant",
                  row.record.face?.seat != .right else { return nil }
            return (id, row.content)
        }
    }

    struct Holding {
        var shown: InHand?
        var selecting = false
        var aside = false
        var checked: Int?
        var stood: Stood?
        var row: (block: String, row: Int)?
        var changes: Task<Void, Never>?
    }

    struct Stood {
        let message: String
        let after: String?
        let whole: Bool
    }

    var hand: ConversationHand? { quiet ? nil : appModel?.hand(in: sessionID) }

    func observeHand() {
        holding.changes?.cancel()
        holding = Holding()
        attachments.takesAsks = hand != nil
        guard let hand else { return }
        let changes = Observations { hand.thing }
        holding.changes = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled, let self else { return }
                showHand()
            }
        }
    }

    func userSelects(press: Bool = false, link: Bool = false, byPerson: Bool, _ act: () -> Void) {
        if press { cancelSelection() }
        let before = textView.selectedRange(), within = holding.selecting
        holding.selecting = true
        act()
        holding.selecting = within
        guard !within else { return }
        let now = textView.selectedRange()
        if now != before { cancelSelection() }
        guard !pendingOpen, let hand else { return }
        if link, now.length == 0 || now == before { return showHand() }
        guard now.length > 0 ? press || now != before : press || before.length > 0 else { return }
        holding.aside = !byPerson
        guard byPerson else { return }
        hand.take(selected(now))
        holding.shown = hand.thing
        holding.stood = hand.thing.flatMap { remembered($0) }
    }

    func askAboutSelection() {
        cancelSelection()
        guard let hand, let words = selected(textView.selectedRange()) else { return }
        holding.aside = false
        hand.take(words)
        holding.shown = words
        holding.stood = remembered(words)
        composer?.come()
    }

    private func remembered(_ held: InHand) -> Stood? {
        guard knowsMessage(held.message) else { return nil }
        let oldest = oldestKnown(with: held.message)?.messageID
        return Stood(message: held.message, after: oldest == held.message ? nil : oldest, whole: held.through.map { knowsMessage($0) } != false)
    }

    func pressedHostedWords() {
        cancelSelection()
        if let hand, let held = hand.thing, held.kind == .words, !held.outside { hand.letGo() }
    }

    func judgeHand(after step: TranscriptPressStep) {
        guard step.issue == nil, let hand, let held = hand.thing, !held.outside else { return }
        let stood = holding.stood
        holding.stood = remembered(held)
        guard knowsMessage(held.message) else {
            if stood?.message == held.message, completeDocument || stood?.after.map({ knowsMessage($0) }) == true { hand.letGo() }
            return
        }
        let last = held.through ?? held.message
        if stood?.message == held.message, stood?.whole == true, !knowsMessage(last) {
            hand.letGo()
            return
        }
        guard holdsWhole(held.message), step.edits.contains(where: { edit in
            edit.removed > edit.inserted.count || edit.inserted.contains { $0.block.messageID == held.message || $0.block.messageID == last }
        }) else { return }
        if let said = knownWords(from: held.message, through: last), TranscriptSaid.missing(held, from: said) { hand.letGo() }
    }

    func showHand() {
        guard !holding.selecting, !pendingOpen, let hand else { return }
        let thing = hand.thing, before = holding.shown, now = textView.selectedRange()
        if thing != before {
            cancelSelection()
            holding.shown = thing
            holding.checked = nil
            holding.stood = thing.flatMap { remembered($0) }
        }
        guard let thing, thing.kind == .words else {
            if before?.kind == .words, !holding.aside, now.length > 0 { letGoSelection() }
            return
        }
        if thing != before { holding.aside = false }
        guard !holding.aside else { return }
        if now.length > 0, holding.checked == version, let edges = edges(of: now), edges.start == thing.start, edges.end == thing.end { return }
        holding.checked = version
        guard let range = range(of: thing) else {
            if now.length > 0 { letGoSelection() }
            return
        }
        if range != now { textView.setSelectedRange(range) }
    }

    private func selected(_ range: NSRange) -> InHand? {
        var held = selection(range)
        held?.page = openWords(in: range)?.link
        return held
    }

    private func range(of held: InHand) -> NSRange? {
        guard let from = held.start, let to = held.end else { return nil }
        let string = storage.string as NSString
        let head = held.words.map { String($0.prefix { !$0.isNewline }.prefix(400)) }.flatMap { $0.isEmpty ? nil : $0 }
        guard let first = index[from.block], let last = index[to.block], first <= last, selectable(first), selectable(last) else {
            guard let head, from.block == to.block, !knows(from.block) else { return nil }
            let length = to.offset - from.offset
            for position in shown.blocks.indices where shown.blocks[position].messageID == held.message && selectable(position) {
                let block = NSRange(location: start(position), length: lengths[position])
                let found = string.range(of: head, options: .literal, range: block)
                if found.location != NSNotFound { return NSIntersectionRange(NSRange(location: found.location, length: length), block) }
            }
            return nil
        }
        let begins = start(first) + min(from.offset, lengths[first]), ends = start(last) + min(to.offset, lengths[last])
        let range = NSRange(location: begins, length: max(0, ends - begins))
        var drawnElsewhere = false
        if case .attachment = shown.blocks[first].kind { drawnElsewhere = true }
        guard let head, !drawnElsewhere else { return range.length > 0 ? range : nil }
        let block = NSRange(location: start(first), length: lengths[first])
        let there = NSIntersectionRange(NSRange(location: begins, length: head.utf16.count), block)
        if string.compare(head, options: .literal, range: there) == .orderedSame { return range.length > 0 ? range : nil }
        let found = string.range(of: head, options: .literal, range: block)
        guard found.location != NSNotFound else { return nil }
        let until = first == last ? min(NSMaxRange(block), found.location + range.length) : ends
        return NSRange(location: found.location, length: until - found.location)
    }

    func thing(_ position: Int) -> InHand? {
        let block = shown.blocks[position], place = InHand.Place(block: block.id)
        switch block.kind {
        case .gap, .foldHeadline, .attachment: return nil
        case .change(let change): return InHand(.step, line: change.line, message: block.messageID, start: place)
        case .foldDetail(let text, _): return InHand(.step, line: text, message: block.messageID, start: place)
        case .code(_, let text):
            let code = text.replacingOccurrences(of: "\u{2028}", with: "\n")
            let line = code.split(whereSeparator: \.isNewline).first { ChatTranscriptPresentation.hasVisibleText($0) }.map(String.init)
            return InHand(.code, line: line ?? "Code", message: block.messageID, start: place, words: code)
        case .listItem(let marker, _, _):
            let lead = min(marker.utf16.count + 2, lengths[position])
            return selected(NSRange(location: start(position) + lead, length: lengths[position] - lead)) ?? message(block.messageID)
        default: return message(block.messageID)
        }
    }

    func message(_ id: String) -> InHand {
        let begins = knownBlocks(ofMessage: id).lazy.compactMap { TranscriptFindText($0)?.pieces.first?.text }
            .first { ChatTranscriptPresentation.hasVisibleText($0) }
        return InHand(.message, line: begins ?? "This message", message: id, words: begins.map { String($0.prefix(InHand.wordsLimit)) })
    }

    func askAbout(_ asked: InHand, in block: String? = nil, on face: FaceAttention? = nil) {
        cancelSelection()
        guard let hand else { return }
        var held = asked
        if let block {
            if held.message.isEmpty { held.message = knownBlock(block)?.messageID ?? "" }
            if held.start?.block.isEmpty != false { held.start = InHand.Place(block: block, offset: held.start?.offset ?? 0) }
        }
        if let face { face.takes(held, into: hand) } else { hand.take(held) }
        composer?.come()
    }

    var composer: ComposerEditor? { ComposerEditor.standing(in: textView.window, for: sessionID) }

    var lastSaid: String? {
        let blocks = knownBlocks
        let own = blocks.lastIndex { block in
            guard case .user(_, let tag, _) = block.kind else { return false }
            return tag?.automated != true && ChatTranscriptPresentation.hasVisibleText(block.source)
        }
        let sends = appModel?.chatSent[sessionID] ?? []
        guard let send = sends.last(where: { $0.isShown && ChatTranscriptPresentation.hasVisibleText($0.text) }), !knowsMessage(send.id) else {
            return own.map { blocks[$0].source }
        }
        if let own, case let before?? = appModel?.chatSentAfter[send.id],
           own > (before.isEmpty ? -1 : blocks.lastIndex { before.contains($0.messageID) } ?? blocks.count) { return blocks[own].source }
        return send.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func turnPage(up: Bool) {
        chooseDestination()
        readerMove(onlyIfScrolled: true) {
            textView.doCommand(by: up ? #selector(NSResponder.scrollPageUp(_:)) : #selector(NSResponder.scrollPageDown(_:)))
        }
    }

    func goTo(_ held: InHand) {
        chooseDestination()
        if held.spot != nil, let appModel { return ThingOpening.returnTo(held, session: sessionID, appModel) }
        if let piece = held.madePiece, held.message.isEmpty, let appModel { return MadeHand.show(piece.reference, version: piece.version, appModel) }
        if held.outside { return SystemToastCenter.shared.push(info: held.whereOutside) }
        if MacFaceLinks.goTo(held) { return }
        if let session = held.session, session != sessionID, !held.message.isEmpty {
            return MacFaceLinks.show(.init(page: "chat", item: nil, session: session, message: held.message))
        }
        let message: String
        if held.message.isEmpty || held.drawingBlock != nil {
            guard let block = standing(for: held), let found = knownBlock(block) else {
                if completeDocument { return revealMissing() }
                model.history.destination = .whole { [weak self] in self?.goTo(held) }
                return reachAll()
            }
            message = found.messageID
        } else { message = held.message }
        let said = held.kind == .words ? held.line.trimmingCharacters(in: CharacterSet(charactersIn: "…")) : nil
        reveal(TranscriptReveal(session: sessionID, message: message, passage: said, held: held))
    }

    func goToSent(_ message: String) {
        let saved: InHand? = knownBlocks(ofMessage: message).lazy.compactMap { block in
            if case .hand(let held) = block.kind { return held }
            return nil
        }.first
        if let held = saved ?? appModel?.chatSent[sessionID]?.first(where: { $0.id == message })?.inHand { goTo(held) }
    }

    func standing(for held: InHand) -> String? {
        if let block = held.drawingBlock { return knows(block) ? block : nil }
        if let own = held.start?.block {
            if knows(own) { return own }
            if own.contains("@shown-"), knows(TranscriptBlockID.shown(held.message)) { return TranscriptBlockID.shown(held.message) }
            if let group = knownBlocks(ofMessage: held.message).first(where: { block in
                guard case .attachment(.images(let message, let indices)) = block.kind else { return false }
                return indices.contains { TranscriptAttachmentKind.image.blockID(messageID: message, index: $0) == own }
            }) { return group.id }
        }
        guard held.kind == .view, let pane = held.page.flatMap(PageFaceKey.paneParts)?.id else { return nil }
        return knownBlocks.last { block in
            if case .attachment(.view(_, let view)) = block.kind { return view.pane == pane }
            return false
        }?.id
    }

    func landing(on held: InHand, at position: Int) -> FindLanding? {
        if held.kind == .words { return range(of: held).map { FindLanding(range: $0, depth: 0.5, passage: "") } }
        guard held.kind == .row, case .attachment(.table(let table)) = shown.blocks[position].kind else { return nil }
        guard let row = table.row(of: held) else { return nil }
        return FindLanding(range: NSRange(location: start(position), length: lengths[position]),
                           depth: min(1, (CGFloat(row) + 1.5) / CGFloat(table.rows.count + 1)), passage: "")
    }

    func seekRow(of held: InHand, in block: TranscriptBlock) {
        if let point = held.crossing {
            guard showChange(point, in: block) else { return showToast("I can’t match that change to this answer now.") }
            revealCases(block.id)
            return
        }
        guard held.kind == .row, case .attachment(.table(let table)) = block.kind, let row = table.row(of: held),
              let box = attachments.box(block.id) else { return }
        holding.row = (block.id, row)
        box.sought = row
    }

    func rowLanded(_ blockID: String, _ row: Int, _ frame: CGRect) {
        if attachments.turning?.blockID == blockID {
            return attachments.turns(blockID, seeking: true) { [weak self] in self?.rowLanded(blockID, row, frame) }
        }
        attachments.box(blockID)?.sought = nil
        guard let sought = holding.row, sought.block == blockID, sought.row == row else { return }
        holding.row = nil
        guard !pendingOpen, let host = attachments.view(blockID) else { return }
        readerMove { center(host.frame.minY + frame.midY) }
    }
}
