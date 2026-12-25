import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+Sessions.swift` | Which conversation is open on this phone: another one opens at once from what the phone holds, or a new one starts; ours is the one the Mac names, begun here only when the Mac has said that none exists, and never the one the user started |

extension ChatStore {
    var openingConversation: String? {
        begunHere.first { holdsUnsent($0) } ?? iCloudSyncEngine.shared.availableChatAnchorID
    }

    var begunHere: [String] { [locallyCreatedSessionID, firstSessionID].compactMap { $0 } }

    private func holdsUnsent(_ session: String) -> Bool {
        draft(in: session) != nil || outgoing.contains { $0.sessionID == session }
            || unsentSpeech.contains { $0.session == session && !belongsElsewhere($0) }
    }

    func bindConversation() {
        guard selectedSessionID == nil || outgoing.contains(where: { isUnplaced($0) }), let ours = ourConversation() else { return }
        placeQueuedSends(in: ours)
        if selectedSessionID == nil { setSelectedSessionID(ours) }
    }

    func ourConversation() -> String? {
        if let ours = iCloudSyncEngine.shared.availableChatAnchorID { return ours }
        guard ConversationShelf.shared.isBeforeFirstWords else { return nil }
        if let firstSessionID { return firstSessionID }
        let first = UUID().uuidString
        markFirstSession(first)
        return first
    }

    func switchSession(to sessionID: String, using client: PairedMacClient) {
        guard !isSwitchingSession, let clean = Self.cleanSessionID(sessionID) else { return }
        guard clean != shownSessionID else { return refresh(using: client) }
        open(clean)
    }

    func switchToMainSession(using client: PairedMacClient) {
        guard !isSwitchingSession else { return }
        if let mainConversation { return switchSession(to: mainConversation, using: client) }
        guard selectedSessionID != nil else { return refresh(using: client) }
        open(nil)
    }

    func startNewSession() {
        let fresh = UUID().uuidString
        MobileChatSelectionIntent.selectSession(fresh)
        markLocallyCreatedSession(fresh)
        open(fresh)
    }

    private func open(_ session: String?) {
        voiceLine?.leavePlace()
        cancelSessionSwitch()
        errorBanner = nil
        setSelectedSessionID(session)
        scheduleQueuedSendDrain()
    }

    func cancelSessionSwitch() {
        sessionSwitchGeneration &+= 1
        isSwitchingSession = false
    }

    func refresh(using client: PairedMacClient) {
        Task { await client.pollICloudRepliesNow() }
    }
}
