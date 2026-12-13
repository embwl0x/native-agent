import Foundation
import NativeAgentShared
// Blueprint: | `ChatStore+PendingExchanges.swift` | Durable reply observation; unknown delivery retains its exact request and late replies |

enum ChatWaitStatusPresentation {
    static let unacknowledged = "Waiting for your Mac to receive this"
    static let deliveryUnconfirmed = "Couldn't confirm it arrived — Retry"
    static let deliveryUnconfirmedWithoutRetry = "Couldn't confirm it arrived. Still watching for a reply."

    static func ageText(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, let minutes = Int(exactly: (max(0, seconds) / 60).rounded(.towardZero)) else { return "age unavailable" }
        let clamped = max(0, seconds)
        if clamped < 60 { return "just now" }
        if minutes < 60 { return minutes == 1 ? "1 min ago" : "\(minutes) min ago" }
        let hours = minutes / 60
        return hours == 1 ? "1 hr ago" : "\(hours) hr ago"
    }

    static func line(activity: String?, age: TimeInterval) -> String {
        let clean = (activity ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else {
            return unacknowledged
        }
        return "\(clean) · \(ageText(age))"
    }
}

struct ChatPendingExchange: Codable, Equatable, Sendable {
    struct ExpiredRequest: Codable, Equatable, Sendable {
        let message: String
    }

    struct RetainedRequest: Codable, Equatable, Sendable {
        let text: String
        let controls: ChatRuntimeControls
        let attachments: [MultimodalAttachment]
        let appendedUserId: UUID?
        var suppressRemoteUserAppend: Bool? = nil
        var replacementAssistantMessageID: UUID? = nil
        var talkOnlySpeech: Bool? = nil
    }

    var correlationID: String
    let sessionID: String?
    let placeholderID: UUID
    var request: RetainedRequest
    var partialText: String
    var partialSequence: Int? = nil
    var activity: String?
    var updatedAt: Date
    var acknowledged: Bool
    var expiredRequest: ExpiredRequest? = nil
    var deliveryUnconfirmed: Bool = false
    var deliveryAccepted: Bool = false

    var isExpired: Bool { expiredRequest != nil }

    func statusLine(now: Date = Date()) -> String {
        if deliveryUnconfirmed { return ChatWaitStatusPresentation.deliveryUnconfirmed }
        if !deliveryAccepted, !acknowledged { return ChatWaitStatusPresentation.unacknowledged }
        return ChatWaitStatusPresentation.line(
            activity: acknowledged ? (activity ?? "Mac received it") : nil,
            age: now.timeIntervalSince(updatedAt)
        )
    }
}

@MainActor
extension ChatStore {

    func persistPendingExchanges() {
        guard storageErrors[Self.pendingExchangesKey] == nil else { return }
        if pendingExchanges.isEmpty {
            storage.remove(key: Self.pendingExchangesKey)
            return
        }
        let rows = pendingExchanges
        storage.save(key: Self.pendingExchangesKey, value: { Array(rows.values) }) { [weak self] error in
            Task { @MainActor in self?.errorBanner = "Pending chat could not be saved: \(error.localizedDescription)" }
        }
    }


    var activeTurnRunIDs: Set<String> {
        let session = Self.cleanSessionID(selectedSessionID)
        let handedOver = pendingExchanges.values.filter { $0.sessionID == session && !$0.isExpired }.map(\.correlationID)
        let messageIDs = Set(messages.map(\.id))
        let live = liveTurnBubbles.filter { messageIDs.contains($0.value) }.keys
        let queued = queuedSends.filter { Self.cleanSessionID($0.sessionID) == session && inFlightSendIDs.contains($0.id.uuidString) }.map { $0.id.uuidString }
        let visible = pendingICloudPlaceholders.filter { messageIDs.contains($0.value) }.keys
        return Set(handedOver).union(visible).union(queued).union(live)
    }

    var activeTurnHeardByMac: Bool? {
        let runs = activeTurnRunIDs
        guard !runs.isEmpty else { return nil }
        return runs.contains { liveTurnBubbles[$0] != nil || pendingExchanges[$0]?.acknowledged == true }
    }


    func openPendingExchange(
        correlationID: String,
        sessionID: String?,
        placeholderID: UUID,
        args: ChatPendingExchange.RetainedRequest
    ) {
        if pendingExchanges[correlationID]?.deliveryUnconfirmed == true,
           errorBanner == ChatWaitStatusPresentation.deliveryUnconfirmed
            || errorBanner == ChatWaitStatusPresentation.deliveryUnconfirmedWithoutRetry {
            errorBanner = nil
        }
        pendingExchanges[correlationID] = ChatPendingExchange(
            correlationID: correlationID,
            sessionID: Self.cleanSessionID(sessionID),
            placeholderID: placeholderID,
            request: args,
            partialText: "",
            activity: nil,
            updatedAt: Date(),
            acknowledged: false
        )
        showWaitStatus(correlationID: correlationID)
    }

    func renamePendingExchange(from oldID: String, to newID: String) {
        guard oldID != newID, var record = pendingExchanges.removeValue(forKey: oldID) else { return }
        record.correlationID = newID
        pendingExchanges[newID] = record
    }

    func markPendingExchangeExpired(
        correlationID: String,
        message: String
    ) {
        iCloudBridge.shared.retireDelivery(for: correlationID)
        guard var record = pendingExchanges[correlationID] else { return }
        record.expiredRequest = ChatPendingExchange.ExpiredRequest(message: message)
        record.updatedAt = Date()
        pendingExchanges[correlationID] = record
    }

    func expiredExchange(for placeholderID: UUID) -> ChatPendingExchange? {
        pendingExchanges.values.first { $0.isExpired && $0.placeholderID == placeholderID && messages.contains(where: { $0.id == placeholderID }) }
    }

    func acceptStreamingText(_ text: String, sequence: Int, correlationID: String) -> Bool {
        guard sequence >= 0 else { return false }
        if var record = pendingExchanges[correlationID] {
            if let previous = record.partialSequence {
                guard sequence > previous else { return false }
            } else if !record.partialText.isEmpty {
                guard text.utf8.starts(with: record.partialText.utf8) else { return false }
            }
            record.partialText = text
            record.partialSequence = sequence
            pendingExchanges[correlationID] = record
        } else {
            if let previous = maxDeltaSeqByCorrelation[correlationID], sequence <= previous { return false }
            maxDeltaSeqByCorrelation[correlationID] = sequence
        }
        return true
    }

    func noteEvidencedActivity(correlationID: String, activity: String?) {
        noteDeliveryAccepted(correlationID)
        guard var record = pendingExchanges[correlationID] else { return }
        record.acknowledged = true
        record.updatedAt = Date()
        if let activity = activity?.trimmingCharacters(in: .whitespacesAndNewlines), !activity.isEmpty {
            record.activity = activity
        }
        pendingExchanges[correlationID] = record
    }

    func noteDeliveryAccepted(_ correlationID: String) {
        queuedSends.removeAll { $0.id.uuidString == correlationID }
        guard var record = pendingExchanges[correlationID] else { return }
        let wasUnconfirmed = record.deliveryUnconfirmed
        record.deliveryUnconfirmed = false
        record.deliveryAccepted = true
        pendingExchanges[correlationID] = record
        if wasUnconfirmed {
            if errorBanner == ChatWaitStatusPresentation.deliveryUnconfirmed
                || errorBanner == ChatWaitStatusPresentation.deliveryUnconfirmedWithoutRetry { errorBanner = nil }
            if let index = messages.firstIndex(where: { $0.id == record.placeholderID }) {
                messages[index].text = record.partialText
                messages[index].isStreaming = true
                messages[index].completionState = nil
            }
        }
    }

    func markDeliveryUnconfirmed(_ correlationID: String) {
        guard var record = pendingExchanges[correlationID], !record.acknowledged, !record.deliveryAccepted, !record.isExpired else { return }
        record.deliveryUnconfirmed = true
        pendingExchanges[correlationID] = record
        let canRetry = queuedSends.contains { $0.id.uuidString == correlationID && $0.preparedMessage != nil }
        let status = canRetry ? ChatWaitStatusPresentation.deliveryUnconfirmed
            : ChatWaitStatusPresentation.deliveryUnconfirmedWithoutRetry
        iCloudBridge.shared.retireDelivery(for: correlationID)
        if let index = messages.firstIndex(where: { $0.id == record.placeholderID }) {
            messages[index].text = status
            messages[index].isStreaming = false
            messages[index].completionState = "delivery_unconfirmed"
        }
        streamingHintsByMessageId.removeValue(forKey: record.placeholderID)
        if record.sessionID == Self.cleanSessionID(selectedSessionID) {
            errorBanner = status
        }
        releaseLoading(for: record.placeholderID)
    }

    func closePendingExchange(_ correlationID: String) {
        iCloudBridge.shared.retireDelivery(for: correlationID)
        pendingExchanges.removeValue(forKey: correlationID)
    }

    func showWaitStatus(correlationID: String) {
        guard let record = pendingExchanges[correlationID],
              let placeholderId = pendingICloudPlaceholders[correlationID]
        else { return }
        streamingHintsByMessageId[placeholderId] = record.statusLine()
    }


    @discardableResult
    func restorePendingExchanges(for sessionID: String?) -> [String] {
        let session = Self.cleanSessionID(sessionID)
        var restored: [String] = []
        let transcript = messages
        let firstPositions = Dictionary(transcript.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: min)
        let firstUserPositions: [String: Int] = Dictionary(transcript.enumerated().compactMap { index, message in
            message.role == .user ? message.runId.map { ($0, index) } : nil
        }, uniquingKeysWith: min)
        func position(_ record: ChatPendingExchange) -> Int {
            guard let userID = record.request.appendedUserId else { return transcript.endIndex }
            return min(firstPositions[userID] ?? transcript.endIndex, firstUserPositions[record.correlationID] ?? transcript.endIndex)
        }
        let ordered = pendingExchanges.values.filter { $0.sessionID == session }.sorted {
            let left = position($0), right = position($1)
            if left != right { return left < right }
            if $0.updatedAt != $1.updatedAt { return $0.updatedAt < $1.updatedAt }
            return $0.correlationID < $1.correlationID
        }
        for record in ordered {
            if let retained = record.expiredRequest {
                restoreExpiredExchange(record, retained: retained)
                continue
            }
            if record.deliveryUnconfirmed {
                insertPendingUserIfNeeded(pendingId: record.correlationID, before: record.placeholderID)
                if !messages.contains(where: { $0.id == record.placeholderID }) {
                    insertRestoredPlaceholder(ChatMessage(id: record.placeholderID, role: .assistant, text: "", runId: record.correlationID), for: record)
                }
                pendingICloudPlaceholders[record.correlationID] = record.placeholderID
                resolvedICloudReplyIds.remove(record.correlationID)
                retiredPendingPlaceholders.removeValue(forKey: record.correlationID)
                markDeliveryUnconfirmed(record.correlationID)
                restored.append(record.correlationID)
                continue
            }
            if let index = messages.firstIndex(where: { $0.id == record.placeholderID }) {
                var bubble = messages[index]
                if !record.partialText.isEmpty, bubble.text.isEmpty {
                    bubble.text = record.partialText
                }
                bubble.isStreaming = true
                messages[index] = bubble
            } else {
                insertRestoredPlaceholder(
                    ChatMessage(
                        id: record.placeholderID,
                        role: .assistant,
                        text: record.partialText,
                        isStreaming: true,
                        runId: record.correlationID
                    ), for: record
                )
            }
            pendingICloudPlaceholders[record.correlationID] = record.placeholderID
            resolvedICloudReplyIds.remove(record.correlationID)
            retiredPendingPlaceholders.removeValue(forKey: record.correlationID)
            showWaitStatus(correlationID: record.correlationID)
            restored.append(record.correlationID)
        }
        return restored
    }

    private func insertRestoredPlaceholder(_ bubble: ChatMessage, for record: ChatPendingExchange) {
        insertPendingUserIfNeeded(pendingId: record.correlationID, before: nil)
        if let user = pendingUserMessage(for: record.correlationID),
           let index = messages.firstIndex(where: { $0.id == user.id || ($0.role == .user && $0.runId == record.correlationID) }) {
            messages.insert(bubble, at: messages.index(after: index))
        } else {
            messages.append(bubble)
        }
    }

    private func restoreExpiredExchange(
        _ record: ChatPendingExchange,
        retained: ChatPendingExchange.ExpiredRequest
    ) {
        if let index = messages.firstIndex(where: { $0.id == record.placeholderID }) {
            var bubble = messages[index]
            bubble.isStreaming = false
            if bubble.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                bubble.text = retained.message
            }
            messages[index] = bubble
        } else {
            insertRestoredPlaceholder(
                ChatMessage(
                    id: record.placeholderID,
                    role: .assistant,
                    text: retained.message,
                    isStreaming: false
                ), for: record
            )
        }
        pendingICloudPlaceholders.removeValue(forKey: record.correlationID)
        streamingHintsByMessageId.removeValue(forKey: record.placeholderID)
        retiredPendingPlaceholders.removeValue(forKey: record.correlationID)
    }

    func resumeObservingPendingExchanges() {
        restorePendingExchanges(for: selectedSessionID)
        armReplyStatus()
    }
}
