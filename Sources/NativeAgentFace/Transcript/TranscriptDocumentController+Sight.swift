import AppKit
import NativeAgentShared
import OSLog
// Blueprint: | `TranscriptDocumentController+Sight.swift` | Visible replies and final blocks in a resting window. VoiceOver separates painting from entering a reply as the turn settles. |

extension TranscriptDocumentController {
    func noteSight() {
        guard print != nil, isActive, isDrawn, !pendingOpen, !liveScrolling else { return }
        var sight = revealBottom.map { repliesOnScreen(above: $0) } ?? ReplySight()
        let hud = HUDController.shared
        if pendingReveal != nil || pendingPlace != nil || !isDrawnWhole || (handle === hud.chatTranscript && !hud.chatInSight) {
            sight.ended = []
        }
        if sighted != sight { report(sight: sight) }
    }

    func enteredReply(at character: Int, opening: Bool = false) {
        guard holdsConversation, isActive, isDrawn, !pendingOpen, character >= 0, character < storage.length,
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
        guard let said, let turn = enteredLiveTurn else { return }
        guard said.id == turn else { enteredLiveTurn = nil; return }
        guard !said.writing else { return }
        enteredLiveTurn = nil
        let follows = enteredMessage != said.message && openedLine == textView.selectedRange() && textView.window?.firstResponder === textView
        openedLine = nil
        enteredReply(said.message)
        if follows, isDrawn, holdsConversation, pendingReveal == nil {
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
            do { try TranscriptFaceReply.acknowledged(try await client.act(.visibleReplies(receipt))) }
            catch { log.error("sight untold: \(error.localizedDescription, privacy: .private)") }
        }
    }
}
