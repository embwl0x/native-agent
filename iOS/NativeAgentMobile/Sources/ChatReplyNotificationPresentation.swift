// Blueprint: | `ChatReplyNotificationPresentation.swift` | Whether the foreground conversation owns a reply alert |

@MainActor
enum ChatReplyNotificationPresentation {
    static func ownsVisibleConversation(keys: ChatReplyNotificationKeys) -> Bool {
        guard keys.source == "icloud_chat_reply",
              let store = ChatStore.visibleStore
        else { return false }
        guard let notifiedSessionID = ChatStore.cleanSessionID(keys.sessionID) else { return false }
        if notifiedSessionID == ChatStore.cleanSessionID(store.selectedSessionID) { return true }
        // The first reply may assign a Mac-created session while the visible exchange is still sessionless.
        guard ChatStore.cleanSessionID(store.selectedSessionID) == nil else { return false }
        guard let correlationID = keys.correlationID else { return false }
        return store.pendingExchanges[correlationID].map {
            $0.sessionID == ChatStore.cleanSessionID(store.selectedSessionID)
        } ?? false
    }
}
