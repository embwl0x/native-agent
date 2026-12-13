import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+SharedInbox.swift` | Shared attachment handoff into the persistent chat queue |

extension ChatStore {
    nonisolated static let importedShareIDsKey = "NativeAgentMobile.importedShareIDs.v2"
    private static let legacyImportedShareIDsKey = "NativeAgentMobile.importedShareIDs"

    func importSharedItems(controls: ChatRuntimeControls) {
        sharedInboxControls = controls
        guard !isSwitchingSession, sharedInboxImportTask == nil, admitChatMutation() else { return }
        let generation = sessionSwitchGeneration
        sharedInboxImportTask = Task { [self] in
            defer {
                sharedInboxImportTask = nil
                sharedInboxReadTask = nil
                scheduleQueuedSendDrain()
            }
            do {
                let batch = try await readSharedInbox()
                guard generation == sessionSwitchGeneration else { return }
                if !batch.errors.isEmpty { errorBanner = batch.errors.joined(separator: "\n") }
                let receiptKey = Self.importedShareIDsKey
                var receipts = Set(try await storage.read([String].self, key: receiptKey) ?? [])
                let legacyReceipts = Set(try await storage.read([String].self, key: Self.legacyImportedShareIDsKey) ?? [])
                for (url, item) in batch.items {
                    guard generation == sessionSwitchGeneration else { return }
                    let id = item.id.uuidString
                    let retainedReceipt = receipts.contains(id)
                    if !retainedReceipt {
                        let queued = queuedSends.first { $0.id == item.id }
                        if legacyReceipts.contains(id), queued == nil || queued?.pairingFingerprint != item.pairingFingerprint {
                            errorBanner = "An earlier shared item could not be confirmed in the send queue. Its original file is still waiting."
                            continue
                        }
                        if queued == nil {
                            guard let pairing = item.pairingFingerprint else {
                                do {
                                    errorBanner = try await Task.detached(priority: .utility) { try SharedChatInbox.rejectUnbound(url) }.value
                                } catch {
                                    errorBanner = "Shared item is still waiting: \(error.localizedDescription)"
                                }
                                continue
                            }
                            guard enqueueSend(QueuedChatSend(id: item.id, sessionID: selectedSessionID,
                                text: item.text, controls: controls, attachments: item.attachments,
                                createdAt: item.createdAt, pairingFingerprint: pairing)) else { return }
                        }
                        let accepted = receipts.union([id])
                        do {
                            try await checkpointQueuedSend(item.id, retainingShareIDs: Array(accepted))
                            receipts = accepted
                        } catch {
                            pausedQueueSessionKeys.insert(queueSessionKey(selectedSessionID))
                            throw error
                        }
                    }
                    if retainedReceipt { try await storage.flush() }
                    do {
                        try await Task.detached(priority: .utility) { try SharedChatInbox.retireTransferred(url) }.value
                    } catch {
                        errorBanner = "Shared item is still waiting: \(error.localizedDescription)"
                        continue
                    }
                    receipts.remove(id)
                    let savedReceipts = Array(receipts)
                    storage.save(key: receiptKey, value: { savedReceipts }) { [weak self] error in
                        Task { @MainActor in self?.errorBanner = error.localizedDescription }
                    }
                }
            } catch { errorBanner = "Shared item is still waiting: \(error.localizedDescription)" }
        }
    }

    func readSharedInbox() async throws -> (items: [(URL, SharedChatItem)], errors: [String]) {
        if let sharedInboxReadTask { return try await sharedInboxReadTask.value }
        let task = Task.detached(priority: .utility) { try SharedChatInbox.readPendingItems() }
        sharedInboxReadTask = task
        do {
            let batch = try await task.value
            if batch.items.isEmpty { sharedInboxReadTask = nil }
            return batch
        } catch { sharedInboxReadTask = nil; throw error }
    }

    func scheduleSharedInboxRetry() {
        guard sharedInboxControls != nil else { return }
        Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, let controls = self.sharedInboxControls,
                  self.queuedSendsForSelectedSession.count < QueuedChatSend.maxPerSession else { return }
            self.importSharedItems(controls: controls)
        }
    }
}
