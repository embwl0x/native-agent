import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Drafts.swift` | What is typed and attached but not sent: saved as it changes, by pairing and conversation, and left with the Mac it was written for |

extension ChatStore {
    func draft(in session: String) -> ChatDraft? {
        let pairing = currentPairing ?? ""
        return drafts.first { $0.session == session && $0.pairing == pairing }
    }

    func keepDraft(_ text: String, controls: ChatRuntimeControls, session: String) {
        let kept = draft(in: session)
        put(ChatDraft(pairing: currentPairing ?? "", session: session, text: text, attachments: kept?.attachments ?? [],
                      controls: kept?.controls ?? controls, inHand: kept?.inHand))
    }

    func clearDraft(in session: String) {
        guard let draft = self.draft(in: session) else { return }
        drafts.removeAll { $0.isInPlace(of: draft) }
    }

    func moveDraft(from session: String, to destination: String) {
        guard session != destination, var draft = self.draft(in: session) else { return }
        clearDraft(in: session)
        draft.session = destination
        bringBack(draft, ahead: false)
    }

    func bringBack(_ draft: ChatDraft, ahead: Bool) {
        defer { draftReloads += 1 }
        guard let there = drafts.first(where: { $0.isInPlace(of: draft) }) else { return put(draft) }
        let (first, last) = ahead ? (draft, there) : (there, draft)
        if let combined = first.followed(by: last) { return put(combined) }
        var held = first
        held.text = ""
        keepUnsentSpeech(UnsentSpeech(id: UUID(), session: first.session, text: first.text,
            reason: "I kept this draft separate because you’re holding something else now.",
            pairing: first.pairing, draft: held))
        put(last)
    }

    func put(_ draft: ChatDraft) {
        guard let index = drafts.firstIndex(where: { $0.isInPlace(of: draft) }) else {
            if !draft.isEmpty { drafts.append(draft) }
            return
        }
        if draft.isEmpty { drafts.remove(at: index) } else if drafts[index] != draft { drafts[index] = draft }
    }

    func bindDrafts(to pairing: String) {
        let unbound = drafts.filter(\.pairing.isEmpty)
        guard !unbound.isEmpty else { return }
        drafts.removeAll(where: \.pairing.isEmpty)
        for var draft in unbound {
            draft.pairing = pairing
            bringBack(draft, ahead: false)
        }
    }

    func leaveDrafts(with pairing: String) {
        let left = drafts.filter { $0.pairing == pairing }
        drafts.removeAll { $0.pairing == pairing }
        for draft in left { leave(draft) }
    }

    func leave(_ draft: ChatDraft) {
        guard draft.hasContent else { return }
        if let restorationTask {
            Task {
                await restorationTask.value
                leave(draft)
            }
            return
        }
        outgoing.append(OutgoingSend(
            id: UUID(), sessionID: draft.session == Self.nilQueueSessionKey ? nil : draft.session,
            text: ChatDraft.words(draft.text, attachments: draft.attachments), inHand: draft.inHand, controls: draft.controls, attachments: draft.attachments,
            createdAt: Date(), pairingFingerprint: draft.pairing, stopped: OutgoingStop(cause: .user, detail: "A draft you hadn't sent.")))
    }
}
