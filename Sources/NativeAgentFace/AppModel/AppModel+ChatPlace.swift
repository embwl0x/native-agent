import Foundation
import NativeAgentShared
import OSLog
// Blueprint: | `AppModel+ChatPlace.swift` | The conversation the user is in, set by their own act in the frame it happens: each choice has one identity, and one passed over is not sent on; the one this window last held stood in as it opens, before the body is there, a new one no body had made yet asked for again under its id, and the usual one when that is gone, whose words stay with it (`standAhead`); one chosen while no body is there is simply where the user is; a new one under the id this window gave it, the body's answer that gives a conversation its contents or a refusal said there with one step back and its words kept, and everything typed or sent in a place moved in one call when it gets its real id |

struct ChatPlace {
    enum Standing: Equatable { case asked, accepted, refused(String) }
    let id: UUID
    let at: Date
    let started: Bool
    let back: String?
    let opening: Task<String, Error>
    var standing: Standing

    var refusal: String? { if case .refused(let reason) = standing { reason } else { nil } }
}

@MainActor
extension AppModel {
    @discardableResult
    func openConversation(_ asked: String, userInitiated: Bool = true, from file: String = #fileID, line: Int = #line) -> Task<String, Error> {
        Logger(subsystem: "NativeAgent", category: "ChatSelection").notice(
            "select \(asked, privacy: .public) from \(file, privacy: .public):\(line) user=\(userInitiated)")
        let place = listedConversation(asked) ?? asked
        guard let made = chatPlaces[place], made.started else {
            return stand(at: place, by: .selectConversation(session: place, userInitiated: userInitiated))
        }
        if made.refusal != nil { return stand(at: place, by: .createConversation(session: place), started: true) }
        return stand(at: place, by: .selectConversation(session: place, userInitiated: userInitiated), started: true,
                     after: made.standing == .asked ? made.opening : nil)
    }

    @discardableResult
    func startConversation() -> Task<String, Error> {
        let session = UUID().uuidString
        let opening = stand(at: session, by: .createConversation(session: session), started: true)
        moveDraft(from: "", to: session)
        return opening
    }

    func loadChatState() async {
        guard activeChatSessionId.isEmpty else { return }
        let asked = chatPlaces[""].flatMap { $0.standing == .asked ? $0.opening : nil }
        _ = await (asked ?? stand(at: "", by: .restoreConversation)).result
    }

    func standAhead(at session: String?, isNew: Bool = false) {
        guard let session else {
            stand(at: "", by: .restoreConversation)
            return
        }
        let opening = stand(at: session, by: isNew ? .createConversation(session: session) : .selectConversation(session: session, userInitiated: false),
                            started: isNew)
        Task { @MainActor in
            guard case .failure(let error) = await opening.result, (error as? WireFailure)?.code == "session_unavailable",
                  activeChatSessionId == session, chatPlaces[session]?.refusal != nil else { return }
            stand(at: "", by: .restoreConversation)
        }
    }

    func retryConversation() {
        if activeChatSessionId.isEmpty { Task { await loadChatState() } } else { openConversation(activeChatSessionId) }
    }

    func leaveConversation() {
        guard let back = chatPlaces[activeChatSessionId]?.back else { return }
        openConversation(back)
    }

    func arrive(at session: String) {
        let left = activeChatSessionId
        if session != left {
            WorkPaneState.shared.endPreviewChoice()
            writing.left(left)
        }
        if !session.isEmpty { picture.conversation(session) }
        activeChatSessionId = session
        guard session != left, let place = chatPlaces[left], place.refusal != nil, !place.started,
              !holdsUnsentWork(left), !hands.holds(left) else { return }
        chatPlaces[left] = nil
    }

    func choosePlace() -> UUID {
        placeChoice = UUID()
        return placeChoice
    }

    func holdsUnsentWork(_ session: String) -> Bool {
        isWriting(in: session) || chatSent[session]?.isEmpty == false
    }

    func isWriting(in place: String) -> Bool {
        let draft = self[draftIn: place]
        return draft?.text.isEmpty == false || draft?.dictating == true || chatPendingAttachments[place]?.isEmpty == false
    }

    func conversationIsOpen(_ session: String) -> Bool {
        guard let place = chatPlaces[session], place.started else { return true }
        return place.standing == .accepted
    }

    func conversationDemand(_ session: String) -> FaceDemand? {
        session.isEmpty || !conversationIsOpen(session) ? nil : .key(.conversation(session: session))
    }

    func conversationIsEmpty(_ session: String) -> Bool {
        let unread = face.slot(.conversation(session: session)).select("unread", as: ConversationFace.self) { read in
            if case .unavailable? = read?.state { true } else { false }
        }
        guard chatSpoken[session] == nil, !unread else { return false }
        if chatPlaces[session]?.started == true { return true }
        return face.slot(.sessions).select("empty:\(session)", as: SessionListFace.self) { $0?.emptyIDs.contains(session) == true }
    }

    func startedConversationsListed(_ list: SessionListFace) {
        for (session, place) in chatPlaces where place.standing == .accepted && list.allIDs.contains(session) { chatPlaces[session] = nil }
    }

    private func listedConversation(_ asked: String) -> String? {
        let listed = face.slot(.sessions).value(as: SessionListFace.self)?.allIDs ?? []
        if chatPlaces[asked]?.started == true || listed.contains(asked) { return asked }
        guard asked.count >= 8 else { return nil }
        let prefix = asked.lowercased()
        var matches = listed.lazy.filter { $0.lowercased().hasPrefix(prefix) }.makeIterator()
        guard let match = matches.next(), matches.next() == nil else { return nil }
        return match
    }

    @discardableResult
    private func stand(at place: String, by act: FaceAct, started: Bool = false, after making: Task<String, Error>? = nil) -> Task<String, Error> {
        let left = activeChatSessionId, earlier = chatPlaces[place]
        var back: String? = left
        if left == place { back = earlier?.back } else if let refused = chatPlaces[left], refused.refusal != nil { back = refused.back }
        if back?.isEmpty == true || back == place { back = nil }
        let id = choosePlace()
        let opening = Task { @MainActor in
            do {
                _ = try await making?.value
                let passedOver = if case .selectConversation = act { placeChoice != id } else { false }
                let session = try await passedOver ? place : acceptedConversation(checkedFaceAct(act))
                settle(place, id, as: session)
                return session
            } catch {
                if client.bodyLeft, case .selectConversation = act, conversationIsOpen(place) { settle(place, id, as: place) }
                else { refuse(place, id, error) }
                throw error
            }
        }
        chatPlaces[place] = ChatPlace(id: id, at: started ? earlier?.at ?? Date() : Date(), started: started, back: back, opening: opening,
                                      standing: earlier?.standing == .accepted ? .accepted : .asked)
        arrive(at: place)
        return opening
    }

    private func settle(_ place: String, _ id: UUID, as session: String) {
        guard chatPlaces[place]?.id == id else { return }
        if chatPlaces[place]?.started == true { chatPlaces[place]?.standing = .accepted } else { chatPlaces[place] = nil }
        if activeChatSessionId == place, !session.isEmpty, chatPlaces[""]?.refusal != nil {
            moveConversation(from: "", to: session)
            chatPlaces[""] = nil
        }
        guard session != place else { return }
        moveConversation(from: place, to: session)
        if activeChatSessionId == place { arrive(at: session) }
    }

    private func refuse(_ place: String, _ id: UUID, _ error: any Error) {
        guard chatPlaces[place]?.id == id else { return }
        if activeChatSessionId == place { setFailureStatus(error, action: "open your conversation") }
        if activeChatSessionId == place || chatPlaces[place]?.started == true || holdsUnsentWork(place) || hands.holds(place) {
            chatPlaces[place]?.standing = .refused(error.localizedDescription)
        } else {
            chatPlaces[place] = nil
        }
    }

    func moveDraft(from place: String, to session: String) {
        guard !session.isEmpty, place != session else { return }
        moveHeldLines(from: place, to: session)
        picture.keepWords(in: session)
        defer { for moved in [session, place] { picture.keepWords(in: moved) } }
        let source = chatComposerDrafts[place]
        guard isWriting(in: place) else {
            hands.move(from: place, to: session)
            return
        }
        if !isWriting(in: session) {
            source?.adopt(session: session)
            if let source { self[draftIn: session] = source }
            chatPendingAttachments[session] = chatPendingAttachments[place]
            hands.move(from: place, to: session)
        } else {
            setAside(submission(in: place), holding: hands[place].thing, in: session)
            hands[place].letGo()
            source?.endDictation(discard: true)
        }
        self[draftIn: place] = nil
        chatPendingAttachments[place] = nil
    }
}
