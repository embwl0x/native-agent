import Foundation
import NativeAgentShared
// Blueprint: | `AppModel+ChatRows.swift` | A conversation row as the user left it: one the body has not listed yet, a new title or pin at once and until the row carries what was saved, and a refused one kept with the reason and both ways out; every title in the window is read here |

@MainActor
extension AppModel {
    func chatRow(_ session: String) -> SessionRowFace? {
        let place = chatPlaces[session]
        guard let row = face.slot(.session(session)).value(as: SessionRowFace.self) else {
            guard let place, place.started || place.refusal != nil else { return nil }
            return SessionRowFace(title: place.started ? ChatShellCopy.newConversationTitle : ChatShellCopy.unopenedTitle, preview: "", surface: "",
                                  date: place.at, isUnread: false, isPinned: nil, isRunning: false, isPresent: false, issue: place.refusal)
        }
        let title = chatTitleEdits[session], pin = chatPinEdits[session]
        guard title != nil || pin != nil || place?.refusal != nil else { return row }
        return SessionRowFace(title: title?.value ?? row.title, preview: row.preview, surface: row.surface, date: row.date,
                              isUnread: row.isUnread, isPinned: pin?.value ?? row.isPinned, isRunning: row.isRunning,
                              isPresent: row.isPresent, issue: chatRowRefusal(session) ?? place?.refusal ?? row.issue)
    }

    func unlistedConversations(_ list: SessionListFace) -> [String] {
        chatPlaces.filter { session, place in
            !session.isEmpty && !list.allIDs.contains(session) && (place.started || place.refusal != nil)
        }.sorted { $0.value.at > $1.value.at }.map(\.key)
    }

    func conversationWords() -> [String: String] {
        let list = face.slot(.sessions).value(as: SessionListFace.self) ?? SessionListFace()
        return Dictionary((list.allIDs + unlistedConversations(list)).compactMap { session in
            chatRow(session).map { (session, $0.title + "\n" + $0.preview) }
        }, uniquingKeysWith: { first, _ in first })
    }

    func chatTitle(_ session: String) -> DetachedChatSessionPresentation? {
        let row = face.slot(.session(session)).select("title", as: SessionRowFace.self) { row in
            row.map { $0.isPresent ? DetachedChatSessionPresentation.available(title: $0.title) : .unavailable }
        }
        if case .available? = row, let edit = chatTitleEdits[session] { return .available(title: edit.value) }
        guard row == nil, chatPlaces[session]?.started == true else { return row }
        return .available(title: ChatShellCopy.newConversationTitle)
    }

    func chatRowRefusal(_ session: String) -> String? { chatTitleEdits[session]?.issue ?? chatPinEdits[session]?.issue }

    func retryChatRow(_ session: String) {
        if let title = chatTitleEdits[session], title.issue != nil { renameConversation(session, to: title.value) }
        if let pin = chatPinEdits[session], pin.issue != nil { pinConversation(session, pin.value) }
    }

    func putBackChatRow(_ session: String) {
        if chatTitleEdits[session]?.issue != nil { chatTitleEdits[session] = nil }
        if chatPinEdits[session]?.issue != nil { chatPinEdits[session] = nil }
    }

    func renameConversation(_ session: String, to title: String) {
        hold(title, in: \.chatTitleEdits, for: session, action: "rename the conversation", reads: { [face] in
            face.slot(.session(session)).value(as: SessionRowFace.self)?.title
        }) {
            guard case .string(let saved) = try await self.checkedFaceAct(.renameConversation(session: session, title: title)).checkedCommit().value else {
                throw self.chatProtocolFailure("the saved title.")
            }
            return saved
        }
    }

    func pinConversation(_ session: String, _ pinned: Bool) {
        hold(pinned, in: \.chatPinEdits, for: session, action: pinned ? "pin the conversation" : "unpin the conversation", reads: { [face] in
            face.slot(.session(session)).value(as: SessionRowFace.self)?.isPinned
        }) {
            let act: FaceAct = pinned ? .pinConversation(session: session) : .unpinConversation(session: session)
            guard case .result(.object(let saved)) = try await self.checkedFaceAct(act), case .bool? = saved["changed"] else {
                throw self.chatProtocolFailure("the saved pin result.")
            }
            return pinned
        }
    }
}
