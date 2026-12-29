import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+UnsentSpeech.swift` | The conversation speech belongs to, and spoken words from the moment they are recognised: saved there under the identity they are sent with, the outgoing message in one step with what was in the box at the press, or left with the reason until the user sends or discards them |

struct UnsentSpeech: Identifiable, Codable, Equatable, Sendable {
    private enum CodingKeys: String, CodingKey { case id, session, text, unsure, evidence, reason, pairing, draft }

    let id: UUID
    let session: String
    var text: String
    var unsure: String?
    var evidence: SpeechUtterance?
    var reason: String
    var pairing: String?
    var draft: ChatDraft?
    var isOnItsWay = false
}

extension ChatStore {
    var speechDestination: String { queueSessionKey(selectedSessionID ?? openingConversation) }

    var unsentSpeechForSelectedSession: [UnsentSpeech] {
        unsentSpeech.filter { !$0.isOnItsWay && (isForThisConversation($0) || belongsElsewhere($0)) }
    }

    private func isForThisConversation(_ spoken: UnsentSpeech) -> Bool {
        let place = spoken.session == Self.nilQueueSessionKey ? queueSessionKey(iCloudSyncEngine.shared.availableChatAnchorID ?? openingConversation) : spoken.session
        return place == speechDestination
    }

    func belongsElsewhere(_ spoken: UnsentSpeech) -> Bool {
        guard let pairing = spoken.pairing, let currentPairing else { return false }
        return pairing != currentPairing
    }

    func takeDraft(_ id: UUID) -> ChatDraft? {
        guard let index = speakingDrafts.firstIndex(where: { $0.id == id }) else { return nil }
        return speakingDrafts.remove(at: index).draft
    }

    func returnDraft(_ id: UUID) {
        guard var draft = takeDraft(id) else { return }
        if let currentPairing, draft.pairing != currentPairing { return leave(draft) }
        if draft.session == Self.nilQueueSessionKey, MobileChatSelectionIntent.explicitlySelectedSessionID == nil {
            draft.session = queueSessionKey(selectedSessionID)
        }
        bringBack(draft, ahead: true)
    }

    func keepUnsentSpeech(_ spoken: UnsentSpeech) { unsentSpeech.append(spoken) }

    func leaveUnsentSpeech(_ id: UUID, because reason: String) {
        guard let index = unsentSpeech.firstIndex(where: { $0.id == id }) else { return }
        unsentSpeech[index].isOnItsWay = false
        unsentSpeech[index].reason = reason
    }

    func editUnsentSpeech(_ id: UUID, text: String) {
        guard let index = unsentSpeech.firstIndex(where: { $0.id == id }), unsentSpeech[index].text != text else { return }
        unsentSpeech[index].text = text
        var evidence = unsentSpeech[index].evidence
        evidence?.correctedText = text
        let doubts = evidence?.doubts ?? []
        unsentSpeech[index].unsure = doubts.isEmpty ? nil : doubts.joined(separator: "\n")
    }

    @discardableResult
    func sendUnsentSpeech(_ id: UUID, client: PairedMacClient, controls: ChatRuntimeControls, viewpoint: MessageViewpoint?) -> ChatSubmission {
        guard let spoken = unsentSpeech.first(where: { $0.id == id }) else { return .refused("These words are no longer here.") }
        let outcome: ChatSubmission
        if belongsElsewhere(spoken) {
            outcome = .refused("The pairing with your Mac changed before these words were sent.")
        } else if !isForThisConversation(spoken) {
            outcome = .refused("The conversation changed before these words were sent.")
        } else {
            var draft = spoken.draft ?? ChatDraft(pairing: spoken.pairing ?? "", session: spoken.session, text: "", attachments: [], controls: controls)
            draft.controls.answerHeard = controls.answerHeard
            draft.controls.heardTo = controls.heardTo
            outcome = submit(draft, client: client, speech: spoken, viewpoint: viewpoint)
        }
        if case .refused(let reason) = outcome { leaveUnsentSpeech(id, because: reason) }
        return outcome
    }

    func discardUnsentSpeech(_ id: UUID) {
        unsentSpeech.removeAll { $0.id == id }
    }
}
