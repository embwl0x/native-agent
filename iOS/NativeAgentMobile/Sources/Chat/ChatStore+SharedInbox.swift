import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+SharedInbox.swift` | What the user shared from another app and has not gone yet: each a message in the line of the conversation it was shared to |

extension ChatStore {
    func sendWhatWasShared() async {
        iCloudSyncEngine.shared.resumeStops()
        await restored()
        importSharedItems()
        await sharedInboxImportTask?.value
    }

    func importSharedItems() {
        sharedInboxRequested = true
        guard iCloudSyncEngine.shared.pairingStore?.repairPaused != true, !isSwitchingSession, sharedInboxImportTask == nil, admitChatMutation() else { return }
        sharedInboxImportTask = Task { [self] in
            defer { sharedInboxImportTask = nil }
            while sharedInboxRequested, !isSwitchingSession {
                sharedInboxRequested = false
                do {
                    let batch = try await SharedChatInbox.pending()
                    sharedPlacesWaiting.removeAll()
                    if !batch.errors.isEmpty { errorBanner = batch.errors.joined(separator: "\n") }
                    for url in batch.files {
                        do {
                            let item = try await SharedChatInbox.read(url)
                            guard iCloudSyncEngine.shared.pairingStore?.repairPaused != true else { sharedInboxRequested = true; return }
                            try await transfer(item, from: url)
                        }
                        catch { errorBanner = error.localizedDescription }
                    }
                } catch { errorBanner = error.localizedDescription }
            }
        }
    }

    private func transfer(_ item: SharedChatItem, from url: URL) async throws {
        let id = item.id.uuidString
        if !importedShares.contains(id) {
            if !wasSubmitted(item.id) {
                guard let pairing = item.pairingFingerprint else {
                    errorBanner = try await Task.detached(priority: .utility) { try SharedChatInbox.rejectUnbound(url) }.value
                    return
                }
                guard let row = shared(item, pairing: pairing), enqueueSend(row) else { return }
            }
            importedShares.append(id)
        }
        do { try await checkpoint() }
        catch {
            if let row = outgoingSend(item.id), !row.receipt.saved, row.withdrawal == nil {
                outgoing.removeAll { $0.id == item.id }
                importedShares.removeAll { $0 == id }
            }
            throw error
        }
        advance()
        try await Task.detached(priority: .utility) { try SharedChatInbox.retireTransferred(url) }.value
        importedShares.removeAll { $0 == id }
    }

    private func shared(_ item: SharedChatItem, pairing: String) -> OutgoingSend? {
        var controls = ChatRuntimeControls.phone
        controls.isShare = true
        let session = item.message?.sessionID ?? item.place?.sessionID ?? selectedSessionID
        var row = OutgoingSend(id: item.id, sessionID: session, text: item.text, handed: item.handed, controls: controls,
                               attachments: item.files, createdAt: item.createdAt, preparedMessage: item.message,
                               pairingFingerprint: pairing, reached: item.message == nil ? .waiting : .leaving)
        guard item.message == nil, let place = item.place, !belongsElsewhere(row), place.sessionID != selectedSessionID,
              !begunHere.contains(place.sessionID) else { return row }
        let sessions = iCloudSyncEngine.shared.sessions
        guard !sessions.isEmpty else {
            sharedPlacesWaiting.insert(place.sessionID)
            return nil
        }
        guard !sessions.contains(where: { $0.id == place.sessionID && $0.archived != true }) else { return row }
        row.sessionID = selectedSessionID
        row.stopped = OutgoingStop(cause: .user, detail: """
            You shared this to \u{201C}\(place.title)\u{201D}, which I can\u{2019}t find in your conversations. Tap Send to put it in this one.
            """)
        return row
    }
}
