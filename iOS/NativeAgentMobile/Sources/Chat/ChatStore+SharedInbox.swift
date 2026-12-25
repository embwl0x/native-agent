import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+SharedInbox.swift` | What the user shared from another app and has not gone yet: each a message in the line of the conversation it was shared to |

extension ChatStore {
    func sendWhatWasShared() async {
        await restored()
        importSharedItems()
        await sharedInboxImportTask?.value
    }

    func importSharedItems() {
        sharedInboxRequested = true
        guard !isSwitchingSession, sharedInboxImportTask == nil, admitChatMutation() else { return }
        let generation = sessionSwitchGeneration
        sharedInboxImportTask = Task { [self] in
            defer { sharedInboxImportTask = nil }
            do {
                let batch = try await Task.detached(priority: .utility) { try SharedChatInbox.readPendingItems() }.value
                guard generation == sessionSwitchGeneration else { return }
                if !batch.errors.isEmpty { errorBanner = batch.errors.joined(separator: "\n") }
                for (url, item) in batch.items {
                    guard generation == sessionSwitchGeneration else { return }
                    let id = item.id.uuidString
                    if !importedShares.contains(id) {
                        if outgoingSend(item.id) == nil {
                            guard let pairing = item.pairingFingerprint else {
                                do {
                                    errorBanner = try await Task.detached(priority: .utility) { try SharedChatInbox.rejectUnbound(url) }.value
                                } catch {
                                    errorBanner = "Shared item is still waiting: \(error.localizedDescription)"
                                }
                                continue
                            }
                            guard let row = shared(item, pairing: pairing) else { continue }
                            guard enqueueSend(row) else { continue }
                        }
                        importedShares.append(id)
                    }
                    try await checkpoint()
                    do {
                        try await Task.detached(priority: .utility) { try SharedChatInbox.retireTransferred(url) }.value
                    } catch {
                        errorBanner = "Shared item is still waiting: \(error.localizedDescription)"
                        continue
                    }
                    importedShares.removeAll { $0 == id }
                }
            } catch { errorBanner = "Shared item is still waiting: \(error.localizedDescription)" }
        }
    }

    private func shared(_ item: SharedChatItem, pairing: String) -> OutgoingSend? {
        var controls = ChatRuntimeControls.phone
        controls.isShare = true
        var row = OutgoingSend(id: item.id, sessionID: item.place?.sessionID ?? selectedSessionID, text: item.text, handed: item.handed, controls: controls,
                               attachments: item.files, createdAt: item.createdAt, preparedMessage: item.message,
                               pairingFingerprint: pairing, reached: item.message == nil ? .waiting : .leaving)
        guard item.message == nil, let place = item.place, !belongsElsewhere(row), place.sessionID != selectedSessionID,
              !begunHere.contains(place.sessionID) else { return row }
        let sessions = iCloudSyncEngine.shared.sessions
        guard !sessions.isEmpty else { return nil }
        guard !sessions.contains(where: { $0.id == place.sessionID && $0.archived != true }) else { return row }
        row.sessionID = selectedSessionID
        row.stopped = OutgoingStop(cause: .user, detail: """
            You shared this to \u{201C}\(place.title)\u{201D}, which I can\u{2019}t find in your conversations. Tap Send to put it in this one.
            """)
        return row
    }
}
