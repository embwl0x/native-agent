import AppKit
import NativeAgentShared
import OSLog
import SwiftUI
// Blueprint: | `TranscriptDocumentController+Sight.swift` | Visible replies and final blocks in a resting window. VoiceOver separates painting from entering a reply as the turn settles. |

extension TranscriptDocumentController {
    var isExposed: Bool {
        guard isActive, isDrawn, environment?.isEnabled == true, let window = textView.window,
              sheetWindow !== window, window.attachedSheet == nil else { return false }
        let hud = HUDController.shared
        return handle !== hud.chatTranscript || hud.chatInSight
    }

    @objc func sheetChanged(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === textView.window else { return }
        sheetWindow = note.name == NSWindow.willBeginSheetNotification ? window : nil
        noteSight()
    }

    func noteSight() {
        let exposed = isExposed
        if wasExposed != exposed {
            wasExposed = exposed
            ChatCommandSeat.shared.read()
            if !exposed {
                if let window = textView.window { SessionDragRows.cancel(in: window) }
                cancelSelection()
                enteredLiveTurn = nil
                enteredMessage = nil
                openedLine = nil
            } else if pendingReveal?.readAnswer == true { revealIfAsked() }
        }
        guard exposed else {
            invalidateSight()
            if sighted != nil { report(sight: nil) }
            return
        }
        guard print != nil, !pendingOpen, !liveScrolling else { return }
        if settling { return didMove() }
        guard let bottom = revealBottom else {
            invalidateSight()
            if sighted != ReplySight() { report(sight: ReplySight()) }
            return
        }
        if sighted == nil { invalidateSight() }
        let ends = !holdsConversation && pendingReveal == nil && pendingPlace == nil && isDrawnWhole
        guard let sight = repliesOnScreen(above: bottom, includingEnds: ends), isExposed else { return }
        if sighted != sight { report(sight: sight) }
    }

    func enteredReply(at character: Int, opening: Bool = false) {
        guard holdsConversation, isExposed, !pendingOpen, character >= 0, character < storage.length,
              let position = block(atCharacter: character),
              shown.blocks.indices.contains(position) else { return }
        openedLine = nil
        let block = shown.blocks[position]
        guard readable(position), block.role == "assistant" else {
            enteredMessage = nil
            return
        }
        guard opening || enteredMessage != block.messageID else { return }
        if let said = held?.notice?.said, said.message == block.messageID, said.writing { enteredLiveTurn = said.id }
        enteredReply(block.messageID)
    }

    func settledReply(_ said: SaidWords?) {
        guard isExposed, let said, let turn = enteredLiveTurn else { return }
        guard said.id == turn else { enteredLiveTurn = nil; return }
        guard !said.writing else { return }
        enteredLiveTurn = nil
        let follows = enteredMessage != said.message && openedLine == textView.selectedRange() && textView.window?.firstResponder === textView
        openedLine = nil
        enteredReply(said.message)
        if follows, holdsConversation, pendingReveal == nil {
            reveal(TranscriptReveal(session: sessionID, message: said.message, readAnswer: true))
        }
    }

    private func enteredReply(_ message: String) {
        enteredMessage = message
        Aloud.answers.entered(message, in: sessionID, reader: readerID, model: appModel)
    }

    func report(sight: ReplySight?) {
        sighted = sight
        guard let client = appModel?.client else { return }
        let before = sightTold, log = positionLog
        var receipt = VisibleReplyReceipt(reader: readerID, session: sessionID, messages: holdsConversation ? [] : sight?.visible ?? [], visible: sight != nil)
        if holdsConversation { receipt.painted = sight?.visible }
        else { receipt.ended = sight?.ended }
        sightTold = Task {
            await before?.value
            do { try await client.act(.visibleReplies(receipt)).checkedAcknowledgement() }
            catch { log.error("sight untold: \(error.localizedDescription, privacy: .private)") }
        }
    }

    func stands(_ window: NSWindow) -> Bool { window.isVisible || window is HUDPanel }

    @objc func windowShown(_ note: Notification) {
        guard let window = note.object as? NSWindow, window === textView.window else { return }
        updateTurnLineActivity()
        guard !quiet else { return }
        if stands(window) {
            submitReader()
            sightTurned()
        } else if print != nil {
            resetSession(sessionID, captured: nil)
        }
    }

    func sightTurned() {
        if !isDrawn {
            finishReveal()
            finishGrowth()
            stepTurnLine(nil)
            stopLayout()
            releaseOpening()
        }
        noteSight()
        if isExposed, pendingReveal?.readAnswer == true { revealIfAsked() }
        continueDocumentLayout()
    }
}
