import AppKit
import Foundation
import NativeAgentShared
import Observation
// Blueprint: | `TranscriptDocumentController+Held.swift` | A reader of what the window holds: opened over the held rows, far enough back to stand on the user's place at once, told as they change, with their things and what went wrong with reading them, and let go; more rows where some are missing near the reader, and the rows round a message sought, asked for through them, and a message said to be gone only on the body's word; the place an earlier window left is taken up as this one takes over |

extension TranscriptDocumentController {
    var keepsPlace: Bool { !quiet && presentation == "conversation" }

    var geometry: TranscriptReaderGeometry {
        TranscriptReaderGeometry(reader: readerID, width: TranscriptMetrics.column, scale: scale, viewportHeight: clip.bounds.height,
                                 viewport: viewportBlocks())
    }

    func submitReader() {
        guard !quiet, let picture = appModel?.picture, !sessionID.isEmpty, print == nil, clip.bounds.height > 0, textView.frame.width > 0,
              textView.window.map(stands) != false else { return }
        let font = TranscriptLook.Mac.font(TranscriptLook.Mac.captionSize, scale: scale)
        let line = max(1, font.ascender - font.descender + font.leading)
        guard let count = Int(exactly: ceil(clip.bounds.height / line)) else {
            model.pressIssue = "The transcript viewport has an invalid height. Resize the window."
            return
        }
        let held = picture.conversation(sessionID), place = pendingPlace, drawn = geometry
        self.held = held
        lastGeometry = drawn
        let print = HeldPrint(held, presentation: presentation, openingParagraphs: max(1, count) + (place.map {
            held.lines(from: $0.openingMessageID, through: $0.message)
        } ?? 0), openingAt: place?.openingMessageID, geometry: drawn, press: picture.press)
        self.print = print
        if keepsPlace { picture.readers.add(self) }
        held.join(readerID, seeking: place?.openingMessageID)
        listen(to: held)
        follow(print.next)
    }

    func takeUpPlace(from files: HeldFiles) {
        guard keepsPlace, let held, let handle, let kept = files.read(HeldConversation.Kept.self, at: files.paths.conversation(sessionID)),
              kept.conversation == sessionID, kept.place != held.place else { return }
        (held.place, handle.places[sessionID]) = (kept.place, kept.place)
        guard let place = kept.place else { return standAtNewest(on: nil) }
        pendingPlace = place
        following = false
        if !held.holds(place.openingMessageID) { held.reach(.message(place.openingMessageID)) }
        restorePlace()
    }

    func releaseReader() {
        stopFollowing()
        heldChanges?.cancel()
        heldChanges = nil
        guard let print else { return }
        if sighted != nil { report(sight: nil) }
        print.close()
        self.print = nil
        held?.leave(readerID)
    }

    private func listen(to held: HeldConversation) {
        heldChanged()
        let id = readerID
        let changes = Observations { [weak appModel] in (held.stamp, appModel.map(HeldConversation.readingsKnown) == true) }
        heldChanges = Task { [weak self] in
            for await _ in changes {
                guard !Task.isCancelled, let self, readerID == id, model.controller === self else { return }
                heldChanged()
            }
        }
    }

    private func heldChanged() {
        guard let held else { return }
        let from = (rows: held.rowsStamp, live: held.live?.things, face: held.live?.record.face, issue: held.issue)
        if thingsFrom.map({ $0 == from }) != true {
            let prior = thingsFrom, old = data
            thingsFrom = from
            data = TranscriptAttachmentData(held)
            var blocks: Set<String>?
            if let prior, prior.issue == from.issue {
                let saved = held.changedThings.flatMap { $0.from == prior.rows ? $0.ids : nil }
                blocks = data.changes(since: old, saved: prior.rows == from.rows ? [] : saved)
            }
            if let environment { attachments.update(hostedData, environment: environment, columnWidth: replyWidth, only: blocks) }
            if old.retries != data.retries { rehover() }
            handle?.find.refresh()
        }
        if model.conversationIssue != held.issue { model.conversationIssue = held.issue }
        if held.issue != nil { cancelHistoryCommands() }
        let waits = version == 0 && !held.isHeld
        if model.waitingForScript != waits { model.waitingForScript = waits }
        print?.give()
        if let life = held.notice?.revision?.life, life != bodyLife {
            bodyLife = life
            sighted = nil
            noteSight()
        }
        settledReply(held.notice?.said)
        revealIfAsked()
        restorePlace()
        openAtUnread()
        if case .row(let row)? = held.gone { endGone(row) }
    }

    func openAtUnread() {
        guard seeksUnread, !pendingOpen, let appModel, let held else { return }
        if let first = held.readingPlace(in: appModel)?.first {
            seeksUnread = false
            reveal(TranscriptReveal(session: sessionID, message: first, depth: 0))
        } else if held.isCurrent, HeldConversation.readingsKnown(in: appModel) { seeksUnread = false }
    }

    private func endGone(_ row: Int) {
        if unreadRow == row {
            unreadRow = nil
            showScroller()
        }
        guard row == 0, !startActions.isEmpty else { return }
        startActions.removeAll()
        model.waitingForCompleteDocument = asksForHistory
        showToast("The beginning of this conversation couldn’t be read.")
    }

    var isDrawnWhole: Bool {
        guard let held else { return completeDocument }
        return pageRows == held.rowsStamp
    }

    func fillNear() {
        guard isDrawnWhole, !completeDocument, let held, print != nil, held.issue == nil, model.pressIssue == nil else { return }
        let fills = joints.compactMap { joint, up in (up ? joint.below : joint.above).map { HeldConversation.Fill(row: $0, up: up) } }
        if !fills.isEmpty { held.fill(Set(fills)) }
    }

    func reachAll() {
        guard isDrawnWhole, !completeDocument, print != nil, model.pressIssue == nil else { return }
        held?.reachAll()
    }

    func reachHistory() {
        guard let asked = pendingReveal, !pendingOpen || completeDocument, print != nil, let held, !knowsMessage(asked.message) else { return }
        guard held.live?.id != asked.message else { return }
        guard !held.holds(asked.message) else {
            if isDrawnWhole { revealMissing() }
            return
        }
        guard held.gone != .message(asked.message) else { return revealMissing() }
        model.waitingForCompleteDocument = true
        held.reach(.message(asked.message))
    }
}
