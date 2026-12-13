import Foundation
import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `ChatStore+Refresh.swift` | Pairing-checked transcript refresh and current conversation adoption |

extension ChatStore {
    func refresh(using client: PairedMacClient) {
        guard Date().timeIntervalSince(lastRefreshAt) >= refreshThrottleSeconds else { return }
        lastRefreshAt = Date()
        let requestedSessionID = Self.cleanSessionID(selectedSessionID ?? mainSessionID)
        Task { @MainActor [weak self] in
            guard let self else { return }
            let read = await client.readChatTranscript(sessionID: requestedSessionID)
            self.applyMacTranscriptRead(read, sessionID: requestedSessionID)
        }
    }

    func applyMacTranscriptRead(_ read: MacTranscriptRead, sessionID: String?) {
        let session = Self.cleanSessionID(sessionID)
        guard session == Self.cleanSessionID(selectedSessionID ?? mainSessionID),
              case .published(let rows, _) = read else { return }
        guard !pendingICloudPlaceholders.isEmpty || !retiredPendingPlaceholders.isEmpty || !liveTurnBubbles.isEmpty else { return }
        let publishedIDs = iCloudSyncEngine.shared.chatTranscripts[session ?? Self.nilQueueSessionKey]?.publishedIDs ?? []
        var repliesByRun: [String: ChatMessage] = [:]
        for row in rows where row.isTerminalReply && publishedIDs.contains(row.id) {
            guard let run = row.runId else { continue }
            liveTurnBubbles.removeValue(forKey: run)
            repliesByRun[run] = row
        }
        resolvePendingReplyFromMac(repliesByRun)
        let movedPast = pendingICloudPlaceholders.filter { pendingId, _ in
            guard let received = rows.firstIndex(where: { $0.role == .user && $0.runId == pendingId }) else { return false }
            return !rows.contains { $0.isTerminalReply && $0.runId == pendingId }
                && rows[(received + 1)...].contains { $0.isTerminalReply }
        }
        for (pendingId, placeholderId) in movedPast {
            settlePendingReply(pendingId, placeholderId: placeholderId)
            messages.removeAll { $0.id == placeholderId }
            onTalkReply?(pendingId, "", true, "That turn ended before a reply. Send it again if you still need it.")
        }
    }
}
