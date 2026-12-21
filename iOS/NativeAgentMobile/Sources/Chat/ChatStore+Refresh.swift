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
    }
}
