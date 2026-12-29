import Foundation
import NativeAgentShared
import UIKit
// Blueprint: | `ChatStore+News.swift` | What a change in the open conversation means here: words as they come, an answer that is finished, even at its first sight, a message that joined another and one that ended without an answer |

extension ChatStore {
    static let stopping = "Stopping\u{2026}"

    func roomChanged(_ session: String, from old: ConversationRoom, to new: ConversationRoom, spoken: ConversationRoom?) {
        settleOutgoing()
        if session == transcriptSessionKey {
            voiceLine?.receive(in: session, live: new, spoken: spoken, previous: old)
        }
        guard !ownRuns.isEmpty || errorBanner == Self.stopping else { return }
        func asked(_ run: String) -> ConversationRoom.Asked? { new.asked[run] ?? spoken?.asked[run] }
        func answer(_ run: String) -> ChatMessage? { new.answer(to: run) ?? spoken?.answer(to: run) }
        func isOver(_ run: String) -> Bool {
            asked(run)?.joined != nil || asked(run)?.ending != nil || answer(run) != nil
        }
        guard session == transcriptSessionKey else {
            for run in ownRuns.keys.filter(isOver) { ownRuns[run] = nil }
            return
        }
        for run in ownRuns.keys.filter({ asked($0)?.joined != nil }) {
            guard let reader = asked(run)?.joined else { continue }
            if ownRuns.removeValue(forKey: run) == true { ownRuns[reader] = true }
        }
        var finished = Set(ownRuns.keys.filter(isOver))
        if finished.count > 1 {
            for message in new.messages where message.isTerminalReply && new.publishedIDs.contains(message.id) {
                guard let run = message.runId, finished.remove(run) != nil else { continue }
                ended(run, with: answer(run))
            }
        }
        for run in finished.sorted() { ended(run, with: answer(run)) }
        if errorBanner == Self.stopping, new.openRuns.isEmpty, takenHere.isEmpty, new.readError == nil {
            errorBanner = old.openRuns.contains { answer($0)?.completionState == "completed" } ? "I finished before Stop arrived." : nil
        }
    }

    private func ended(_ run: String, with answer: ChatMessage?) {
        let isSpoken = ownRuns.removeValue(forKey: run)
        guard let answer, answer.completionState == "completed", UIApplication.shared.applicationState == .active, let isSpoken else { return }
        Haptics.replyFinalized()
        if !isSpoken { onReply?(answer) }
    }
}
