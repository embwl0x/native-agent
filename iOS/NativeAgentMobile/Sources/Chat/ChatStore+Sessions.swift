import Foundation
import SwiftUI
import UIKit
import NativeAgentShared
// Blueprint: | `ChatStore+Sessions.swift` | Phone conversation selection, session loading and navigation |

extension ChatStore {
    typealias SessionTranscriptLoader = (String?) async throws -> MacTranscriptRead

    static func shouldReturnToMainSession(
        selectedSessionID: String?,
        mainSessionID: String?,
        availablePinnedSessionIDs: Set<String>,
        locallyCreatedSessionID: String? = nil,
        explicitlySelectedSessionID: String? = nil
    ) -> Bool {
        guard let selected = cleanSessionID(selectedSessionID),
              let main = cleanSessionID(mainSessionID),
              selected != main else { return false }
        if selected == cleanSessionID(locallyCreatedSessionID) { return false }
        if selected == cleanSessionID(explicitlySelectedSessionID) { return false }
        return !availablePinnedSessionIDs.contains(selected)
    }

    func switchSession(to sessionID: String, using client: PairedMacClient) {
        guard !isSwitchingSession, let clean = Self.cleanSessionID(sessionID) else { return }
        guard clean != selectedSessionID else {
            forceSessionRefresh(using: client)
            return
        }
        setSelectedSessionID(clean)
        loadSelectedSession(
            loadTranscript: { sessionID in
                let read = await client.readChatTranscript(sessionID: sessionID)
                guard read == .unavailable, let sessionID else { return read }
                let page = try await iCloudSyncEngine.shared.chatHistoryPage(sessionID: sessionID)
                return .published(page, generation: nil)
            }
        )
    }

    func switchToMainSession(using client: PairedMacClient) {
        guard !isSwitchingSession else { return }
        if let mainSessionID {
            switchSession(to: mainSessionID, using: client)
            return
        }
        guard selectedSessionID != nil || !messages.isEmpty else {
            forceSessionRefresh(using: client)
            return
        }
        setSelectedSessionID(nil)
        loadSelectedSession(
            loadTranscript: { sessionID in await client.readChatTranscript(sessionID: sessionID) }
        )
    }

    func startNewSession() {
        let freshSessionID = UUID().uuidString
        MobileChatSelectionIntent.selectSession(freshSessionID)
        onTalkSessionChange?()
        onSessionChange?()
        cancelSessionSwitch()
        sendTask?.cancel()
        sendTask = nil
        let retiringCorrelations = Set(pendingICloudPlaceholders.keys)
            .union(retiredPendingPlaceholders.keys)
            .union(maxDeltaSeqByCorrelation.keys)
        for correlationID in retiringCorrelations {
            markICloudReplyResolved(correlationID, discardRetainedSend: false)
        }
        showsReplyWaitHint = false
        errorBanner = nil
        isLoading = false
        markLocallyCreatedSession(freshSessionID)
        setSelectedSessionID(freshSessionID)
        messages = []
        lastRefreshAt = .distantPast
    }

    func cancelSessionSwitch() {
        sessionSwitchGeneration &+= 1
        sessionSwitchTask?.cancel()
        sessionSwitchTask = nil
        isSwitchingSession = false
    }

    private func loadSelectedSession(
        loadTranscript: @escaping SessionTranscriptLoader
    ) {
        onTalkSessionChange?()
        onSessionChange?()
        sendTask?.cancel()
        sendTask = nil
        let retiringCorrelations = Set(pendingICloudPlaceholders.keys)
            .union(retiredPendingPlaceholders.keys)
            .union(maxDeltaSeqByCorrelation.keys)
        for correlationID in retiringCorrelations {
            markICloudReplyResolved(correlationID, discardRetainedSend: false)
        }
        showsReplyWaitHint = false
        isSwitchingSession = true
        sessionSwitchGeneration &+= 1
        let switchGeneration = sessionSwitchGeneration
        isLoading = false
        errorBanner = nil
        let loadingSessionID = selectedSessionID
        sessionSwitchTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.finishSessionSwitch(generation: switchGeneration) }
            await self.restorationTask?.value
            guard !Task.isCancelled, self.selectedSessionID == loadingSessionID,
                  self.sessionSwitchGeneration == switchGeneration else { return }
            do {
                let read = try await loadTranscript(loadingSessionID)
                guard !Task.isCancelled, self.selectedSessionID == loadingSessionID else { return }
                self.applyMacTranscriptRead(read, sessionID: loadingSessionID)
                self.restorePendingExchanges(for: loadingSessionID)
                self.lastRefreshAt = Date()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, self.selectedSessionID == loadingSessionID else { return }
                errorBanner = "Could not load this chat."
            }
        }
    }

    private func finishSessionSwitch(generation: UInt64) {
        guard generation == sessionSwitchGeneration else { return }
        sessionSwitchTask = nil
        isSwitchingSession = false
    }

    private func forceSessionRefresh(using client: PairedMacClient) {
        lastRefreshAt = .distantPast
        refresh(using: client)
    }
}
