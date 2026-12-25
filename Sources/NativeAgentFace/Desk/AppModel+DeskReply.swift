import AppKit
import NativeAgentShared
import SwiftUI
// Blueprint: | `AppModel+DeskReply.swift` | A Desk item's Reply pressed in any window (`takingReply`): the question that waits there, read from the waiting list at the press, is taken to where it can be typed; one an approval owns opens that approval; an item that asks nothing is held by its title, and one no longer on the Desk is refused where it was pressed. `bringTyping`, the one way a thing asked about brings the caret: into the window's ask bar and that bar's own hand, else the conversation's composer and the conversation's hand, else the chat opens with it held; the chat's draft is never touched. `answerNote`: what became of an answer, under every row that asks that question and under the opened item's Reply, until the question leaves the waiting list or asks something else (`hearWaitingList`) |

@MainActor extension AppModel {
    func takingReply(_ link: String) throws -> String? {
        guard let reply = DeskReply(link: link) else { return link }
        let list = waitingList
        if let approval = list.approval(over: reply.handle) { return approval.open }
        let desk = face.slot(.page("desk")).value(as: PartFaceSnapshot.self)?.drawnFace
        guard let thing = reply.question(in: list) ?? reply.item(on: desk) else {
            throw PartCallError(code: "item_unavailable", message: "This asks you nothing now, and I don't see it on my Desk.")
        }
        bringTyping(with: thing)
        return nil
    }

    func bringTyping(with thing: InHand) {
        var window = NSApp.currentEvent?.window ?? NSApp.keyWindow
        while let at = window {
            if let bar = ShellAskBarPlace.bar(in: at) {
                if !at.isKeyWindow { at.makeKey() }
                bar.hand.take(thing)
                bar.come()
                return
            }
            if let composer = ComposerEditor.standing(in: at, for: activeChatSessionId) {
                if !at.isKeyWindow { at.makeKey() }
                hands[activeChatSessionId].take(thing)
                composer.come()
                return
            }
            window = at.parent
        }
        hands[activeChatSessionId].take(thing)
        MacFaceLinks.show(.init(page: "chat", item: nil, session: activeChatSessionId, message: nil))
    }

    func answerNote(_ row: PartFace.Row) -> AnyView? {
        guard !askBar.isEmpty, let matter = waitingList.matters.first(where: { matter in
            guard matter.kind == .desk else { return false }
            let link = DeskReply(handle: matter.ref).link
            return row.id == matter.rowID || row.id == matter.id || (row.actions ?? []).contains { $0.open == link }
        }), let sent = DeskReply.hand(on: matter).asked.flatMap({ askBar[SentMessage.answerPlace($0)] }) else { return nil }
        return AnyView(ShellAskedLine(sent: sent) {
            MacFaceLinks.show(.init(page: "chat", item: nil, session: sent.session, message: sent.anchor))
        })
    }

    func hearWaitingList() {
        let lists = Observations { [weak self] in self?.waitingList }
        Task { [weak self] in
            for await list in lists {
                guard let self, let list else { return }
                if list.isWhole { retireAnswers(list) }
            }
        }
    }

    private func retireAnswers(_ list: WaitingFace) {
        let asks = list.matters.filter { $0.kind == .desk }
        for (place, sent) in askBar {
            guard let question = SentMessage.question(at: place), !asks.contains(where: { DeskReply.hand(on: $0).asked == question }) else { continue }
            if let filed = asks.first(where: { DeskReply.hand(on: $0, row: $0.id).asked == question }).flatMap({ DeskReply.hand(on: $0).asked }) {
                askBar[SentMessage.answerPlace(filed)] = sent
            }
            askBar[place] = nil
        }
    }
}
