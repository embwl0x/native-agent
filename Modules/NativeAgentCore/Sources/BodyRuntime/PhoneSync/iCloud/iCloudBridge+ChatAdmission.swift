import Foundation
import AppKit
import Combine
import NativeAgentShared
import PersistenceCore
import NativeAgentCore
import ProviderRouting
import OSLog
import Network
import SenseCore
// Blueprint: | `iCloudBridge+ChatAdmission.swift` | Signed phone chat admission, reply bindings, the turn that read a joined message, recovery and settlement. |

extension iCloudBridge {
    enum ChatAdmission: Sendable {
        case reserved
        case joined(to: String, in: String?)
        case completed, interrupted, cancelled, unreadable, collision, stale, unavailable
    }

    nonisolated static func importStoredStop(runID: String, dataRoot: URL) async throws {
        if let row = try checkedStopInput(runID: runID, dataRoot: dataRoot) {
            try await importStoredStop(row, dataRoot: dataRoot)
        }
    }

    nonisolated static func requestChatStop(session: String, runID: String, dataRoot: URL) async throws -> Bool {
        try await holdingChat(runID, dataRoot: dataRoot) {
            if let row = try checkedStopInput(runID: runID, dataRoot: dataRoot) {
                try await importStoredStop(row, dataRoot: dataRoot)
            }
            if let bound = try ChatCancelFlag.namedSession(dataRoot: dataRoot, runId: runID), bound != session {
                throw CocoaError(.fileReadCorruptFile)
            }
            let request = try ChatCancelFlag.request(dataRoot: dataRoot, sessionId: session, runIDs: [runID])
            try await ChatCancelFlag.save(request)
            return request.hasLiveTarget
        }
    }

    nonisolated private static func checkedStopInput(runID: String, dataRoot: URL) throws -> ChatRecord? {
        guard let row = try savedChat(runID, dataRoot: dataRoot) else { return nil }
        guard row.msgId == runID, row.action == "chat" else { throw CocoaError(.fileReadCorruptFile) }
        return row
    }

    nonisolated private static func importStoredStop(_ row: ChatRecord, dataRoot: URL) async throws {
        guard let session = row.stopRequestedSessionId else { return }
        try await ChatCancelFlag.save(ChatCancelFlag.request(dataRoot: dataRoot, sessionId: session, runIDs: [row.msgId]))
    }

    nonisolated static func reserveChat(_ message: BridgeMessage, dataRoot: URL, canDispatch: Bool, expires: Bool = true) async -> ChatAdmission {
        do {
            let digest = try bodyDigest(message)
            let id = chatKey(message.id)
            return try await holdingChat(message.id, dataRoot: dataRoot) {
                let age = Date().timeIntervalSince(message.timestamp)
                let inWindow = !expires || age <= 24 * 60 * 60 && age >= -15 * 60
                var stopSession: String?
                let saved: ChatRecord?
                do { saved = try savedChat(message.id, dataRoot: dataRoot) }
                catch is Asked.Unreadable { return .unreadable }
                if var row = saved, row.hasAdmission {
                    guard row.id == id, row.msgId == message.id, row.actionDigest == digest,
                          row.direction == "ios_to_mac", row.action == "chat" else { return .collision }
                    if ["completed", "failed_before_answer"].contains(row.state) { return .completed }
                    if let reader = row.joinedRunId { return .joined(to: reader, in: row.assistantSessionId ?? message.sessionID) }
                    if row.state == "reserved", let session = row.assistantSessionId {
                        let path = SessionHistoryReader.liveTranscript(try TurnRunner.resolveSessionId(session), in: dataRoot)
                        let reader = try await DurableFiles.withFileLock(path) { () async throws -> TurnAdmission.Steered? in
                            let saved = try await StandingTranscripts.saved(at: path)
                            guard let input = saved.rows.first(where: { $0.role == "user" && $0.savedRunID == message.id }) else {
                                if let error = saved.cardMayBeUnread { throw error }
                                return nil
                            }
                            return try MessageDelivery.joined(input, root: dataRoot)
                        }
                        if let reader { return .joined(to: reader.runID, in: session) }
                    }
                    if row.stopRequestedSessionId != nil {
                        try await importStoredStop(row, dataRoot: dataRoot)
                        row.stopRequestedSessionId = nil
                        try writeChat(row, dataRoot: dataRoot)
                    }
                    if let session = row.assistantSessionId ?? message.sessionID,
                       try ChatCancelFlag.isStopped(dataRoot: dataRoot, sessionId: session, runId: message.id) {
                        return .cancelled
                    }
                    if row.state == "running", row.assistantSessionId == nil {
                        guard inWindow else { return .stale }
                        if message.timestamp < (try DataRootLife.began(in: dataRoot)) { return .completed }
                        guard canDispatch else { return .unavailable }
                        row.state = "reserved"
                        row.updatedAt = NativeTimestampFormat.plainZulu(Date())
                        try writeChat(row, dataRoot: dataRoot)
                    }
                    if row.state == "reserved" {
                        guard inWindow else { return .stale }
                        return canDispatch ? .reserved : .unavailable
                    }
                    return .interrupted
                }
                if let row = saved {
                    guard row.msgId == message.id, row.direction == "ios_to_mac", row.action == "chat",
                          row.state == "stop_requested", let session = row.stopRequestedSessionId else { return .unreadable }
                    guard session == message.sessionID else { return .collision }
                    try await importStoredStop(row, dataRoot: dataRoot)
                    stopSession = session
                } else {
                    stopSession = try ChatCancelFlag.namedSession(dataRoot: dataRoot, runId: message.id)
                    if let stopSession, stopSession != message.sessionID { return .collision }
                }
                if message.timestamp < (try DataRootLife.began(in: dataRoot)) { return .completed }
                guard inWindow else { return .stale }
                guard canDispatch else { return .unavailable }
                let now = NativeTimestampFormat.plainZulu(Date())
                let row = ChatRecord(id: id, direction: "ios_to_mac", action: "chat",
                                                 state: "reserved", createdAt: now, updatedAt: now,
                                                 attempts: 1, msgId: message.id, actionDigest: digest,
                                                 assistantSessionId: stopSession)
                try writeChat(row, dataRoot: dataRoot)
                return stopSession == nil ? .reserved : .cancelled
            }
        } catch {
            nativeLog("[iCloudBridge] chat reservation unavailable: %@", error.localizedDescription)
            return .unavailable
        }
    }

    nonisolated static func beginChat(_ message: BridgeMessage, sessionID: String, dataRoot: URL) async throws {
        try await holdingChat(message.id, dataRoot: dataRoot) {
            try Task.checkCancellation()
            var row = try readChat(message.id, dataRoot: dataRoot)
            guard row.state == "reserved", row.assistantSessionId == sessionID,
                  row.actionDigest == (try bodyDigest(message)) else {
                throw DeviceSyncError.conflict
            }
            try await importStoredStop(row, dataRoot: dataRoot)
            if try ChatCancelFlag.isStopped(dataRoot: dataRoot, sessionId: sessionID, runId: message.id) { throw CancellationError() }
            row.state = "running"
            row.updatedAt = NativeTimestampFormat.plainZulu(Date())
            try writeChat(row, dataRoot: dataRoot)
        }
    }

    nonisolated static func putBackInLine(_ message: BridgeMessage, session: String, dataRoot: URL) async throws -> Bool {
        guard try !TurnRunner.hasReplyCheckpoint(dataRoot: dataRoot, sessionId: session, runId: message.id) else { return false }
        let transcript = dataRoot.appendingPathComponent("chat/messages/\(session).jsonl")
        let rows = try await StandingTranscripts.saved(at: transcript).rows
        guard !rows.contains(where: { $0.savedRunID == message.id || $0.savedMessageID == message.id }) else { return false }
        return try await holdingChat(message.id, dataRoot: dataRoot) {
            var row = try readChat(message.id, dataRoot: dataRoot)
            guard row.state == "running", row.joinedRunId == nil else { return false }
            row.state = "reserved"
            row.updatedAt = NativeTimestampFormat.plainZulu(Date())
            try writeChat(row, dataRoot: dataRoot)
            return true
        }
    }

    nonisolated static func noteJoined(_ run: String, to reader: String, dataRoot: URL) {
        do {
            guard try savedChat(run, dataRoot: dataRoot) != nil else { return }
            try CredentialFileLock.withLock(Asked.at(dataRoot).line(.chat, chatKey(run))) {
                var row = try readChat(run, dataRoot: dataRoot)
                guard row.hasAdmission, row.direction == "ios_to_mac", row.action == "chat", row.joinedRunId == nil else { return }
                row.joinedRunId = reader
                row.updatedAt = NativeTimestampFormat.plainZulu(Date())
                try writeChat(row, dataRoot: dataRoot)
            }
        } catch { nativeLog("[iCloudBridge] the turn that read phone message %@ was not saved: %@", run, error.localizedDescription) }
    }

    nonisolated static func finishChat(_ message: BridgeMessage, dataRoot: URL) async -> Bool {
        return await settle {
            do {
                return try await holdingChat(message.id, dataRoot: dataRoot) {
                    var row = try Self.readChat(message.id, dataRoot: dataRoot)
                    guard row.hasAdmission, row.msgId == message.id,
                          row.actionDigest == (try bodyDigest(message)) else { return false }
                    if row.state == "completed" { return true }
                    row.state = "completed"
                    row.updatedAt = NativeTimestampFormat.plainZulu(Date())
                    try writeChat(row, dataRoot: dataRoot)
                    return true
                }
            } catch {
                nativeLog("[iCloudBridge] chat outcome could not be saved: %@", error.localizedDescription)
                return false
            }
        }
    }

    nonisolated static func bindReplySession(_ message: BridgeMessage, sessionID: String, dataRoot: URL,
                                            resendRunID: String? = nil, resendSessionID: String? = nil) async throws {
        try await holdingChat(message.id, dataRoot: dataRoot) {
            var row = try readChat(message.id, dataRoot: dataRoot)
            guard row.msgId == message.id,
                  row.actionDigest == (try bodyDigest(message)),
                  row.assistantSessionId == nil || row.assistantSessionId == sessionID else {
                throw CocoaError(.fileReadCorruptFile)
            }
            row.assistantSessionId = sessionID
            if let resendRunID { row.resendRunId = resendRunID }
            if let resendSessionID { row.resendSessionId = resendSessionID }
            try writeChat(row, dataRoot: dataRoot)
        }
    }

    nonisolated static func retainedReplyPublication(id: String, correlationID: String, dataRoot: URL) throws -> BridgeMessage? {
        guard let row = try savedChat(id, dataRoot: dataRoot) else { return nil }
        let secret = try PairingSecret.requireExistingSecret()
        let saved = try checkedPublication(row, id: id, secret: secret)
        guard saved.correlationID == correlationID else { throw CocoaError(.fileReadCorruptFile) }
        return saved
    }

    nonisolated private static func checkedPublication(_ row: ChatRecord, id: String, secret: Data) throws -> BridgeMessage {
        guard row.action == "chat", row.direction == "mac_to_ios", row.msgId == id,
              row.state == "publication_owed" || row.state == "completed", let saved = row.outboundMessage, saved.id == id else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if row.wordsAreGone == true {
            throw DeviceSyncError.underlying(message: "This reply went to the phone more than 30 days ago, and its words are no longer kept.")
        }
        guard saved.verifySignature(secret: secret) else { throw CocoaError(.fileReadCorruptFile) }
        return saved
    }

    nonisolated static func matchesPublicationBody(_ message: BridgeMessage, saved: BridgeMessage) throws -> Bool {
        try sentAgain(message, at: saved.timestamp).canonicalBodyForSigning() == saved.canonicalBodyForSigning()
    }

    nonisolated private static func sentAgain(_ message: BridgeMessage, at timestamp: Date) -> BridgeMessage {
        BridgeMessage.make(id: message.id, sender: message.sender, text: message.text,
            sessionID: message.sessionID, correlationID: message.correlationID,
            metadata: message.metadata, attachments: message.attachments, timestamp: timestamp)
    }

    nonisolated static func matchesReplyPublication(_ message: BridgeMessage, correlationID: String, runID: String) -> Bool {
        let metadata = message.metadata
        return message.correlationID == correlationID
            && isRetainedChatReply(kind: metadata?["kind"], canonicalRun: metadata?["canonicalAnswerRunId"])
            && ((metadata?["assistantRunId"] ?? message.correlationID) == runID
                || metadata?["kind"] == "codex_completion" && metadata?["assistantRunId"] == correlationID)
    }

    nonisolated static func unlinkedReplyPublication(correlationID: String, runID: String, dataRoot: URL) throws -> BridgeMessage? {
        var publication: BridgeMessage?
        for row in try publications(correlationID: correlationID, dataRoot: dataRoot) {
            guard let saved = row.outboundMessage, matchesReplyPublication(saved, correlationID: correlationID, runID: runID) else { continue }
            guard let verified = try retainedReplyPublication(id: saved.id, correlationID: correlationID, dataRoot: dataRoot) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard publication == nil else { throw DeviceSyncError.conflict }
            publication = verified
        }
        return publication
    }

    nonisolated static func linkReplyPublication(_ message: BridgeMessage, dataRoot: URL) async throws {
        guard let correlation = message.correlationID, correlation != message.id else { return }
        try await holdingChat(correlation, dataRoot: dataRoot) {
            var row = try savedChat(correlation, dataRoot: dataRoot)
                ?? ChatRecord(direction: "mac_to_ios", action: "chat", state: "linked", msgId: correlation,
                    assistantSessionId: message.sessionID, targetSourceKey: message.metadata?["targetSourceKey"])
            guard row.msgId == correlation, row.action == "chat",
                  row.replyPublicationId == nil || row.replyPublicationId == message.id else { throw DeviceSyncError.conflict }
            if row.replyPublicationId == message.id { return }
            row.replyPublicationId = message.id
            try writeChat(row, dataRoot: dataRoot)
        }
    }

    nonisolated static func retainPublication(_ message: BridgeMessage, secret: Data, dataRoot: URL) async throws -> BridgeMessage {
        try await holdingChat(message.id, dataRoot: dataRoot) {
            guard let record = try savedChat(message.id, dataRoot: dataRoot) else {
                try writeChat(ChatRecord(direction: "mac_to_ios", action: "chat", state: "publication_owed",
                    msgId: message.id, actionDigest: bodyDigest(message), outboundMessage: message), dataRoot: dataRoot)
                return message
            }
            if record.wordsAreGone == true, let sent = record.outboundMessage {
                let again = sentAgain(message, at: sent.timestamp)
                guard try bodyDigest(again) == record.actionDigest else { throw DeviceSyncError.conflict }
                return try again.signed(with: secret)
            }
            let saved = try checkedPublication(record, id: message.id, secret: secret)
            guard try matchesPublicationBody(message, saved: saved) else { throw DeviceSyncError.conflict }
            return saved
        }
    }

    nonisolated static func completePublication(_ id: String, dataRoot: URL) async throws {
        try await holdingChat(id, dataRoot: dataRoot) {
            var row = try readChat(id, dataRoot: dataRoot)
            guard row.msgId == id, row.outboundMessage?.id == id else { throw CocoaError(.fileReadCorruptFile) }
            guard row.state != "completed" else { return }
            row.state = "completed"
            row.updatedAt = NativeTimestampFormat.plainZulu(Date())
            try writeChat(row, dataRoot: dataRoot)
        }
    }

    nonisolated static func replyReservation(_ correlation: String, session: String, sourceKey: String,
                                             dataRoot: URL) throws -> ChatRecord {
        let row = try savedChat(correlation, dataRoot: dataRoot)
            ?? ChatRecord(direction: "mac_to_ios", action: "chat", state: "linked",
                         msgId: correlation, assistantSessionId: session, targetSourceKey: sourceKey)
        guard row.msgId == correlation, ["ios_to_mac", "mac_to_ios"].contains(row.direction),
              row.action == "chat", row.assistantSessionId == nil || row.assistantSessionId == session else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return row
    }

    nonisolated static func settleReply(_ correlation: String, session: String, sourceKey: String,
                                       state: String, dataRoot: URL) async throws {
        try await settle {
            try await holdingChat(correlation, dataRoot: dataRoot) {
                var row = try replyReservation(correlation, session: session, sourceKey: sourceKey, dataRoot: dataRoot)
                if row.state == state { return }
                row.state = state
                row.updatedAt = NativeTimestampFormat.plainZulu(Date())
                try writeChat(row, dataRoot: dataRoot)
            }
        }
    }
}
