import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import ProviderRouting
import MindCore
import MacNerves
import Darwin
import Observation
// Blueprint: | `TranscriptsFacade+SessionMutations.swift` | Canonical session creation, archive and generation-checked clearing, the window's picture of a conversation going with it |
extension TranscriptsFacade {
    @concurrent public nonisolated func create(id: String = UUID().uuidString, title: String,
                                               sourceKey: String? = nil) async throws -> NativeAgentShared.ChatSession {
        let now = NativeTimestampFormat.plainZulu(Date())
        var sessionRow: [String: JSONValue] = [
            "id": .string(id),
            "title": .string(title),
            "source": .string("app"),
            "threadKind": .string(ChatThreadKind.direct.rawValue),
            "createdAt": .string(now),
            "updatedAt": .string(now),
            "archived": .bool(false),
            "messageCount": .int(0),
            ChatSessionIndexFile.transcriptGenerationKey: .int(0),
        ]
        if let sourceKey, !sourceKey.isEmpty { sessionRow["sourceKey"] = .string(sourceKey) }
        if !ChatShellConversationRow.isMachineTitle(title, session: try NativeAgentShared.ChatSession(row: sessionRow)) {
            sessionRow[ConversationSubject.followsKey] = .bool(false)
        }
        let rowToInsert = sessionRow
        let sessionsPath = DataRootPaths.chatSessionIndex(in: self.dataRoot)
        try await DurableFiles.withFileLock(sessionsPath) {
            var sessions = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath)
            sessions.insert(rowToInsert, at: 0)
            try ChatSessionIndexFile.write(sessions, to: sessionsPath)
        }
        return try NativeAgentShared.ChatSession(row: sessionRow)
    }
    @concurrent public nonisolated func update(id: String, title: String?) async throws -> NativeAgentShared.ChatSession {
        let sessionsPath = DataRootPaths.chatSessionIndex(in: dataRoot)
        let updated: [String: JSONValue]? = try await ChatSessionIndexFile.mutate(at: sessionsPath) { sessions in
            guard let idx = sessions.firstIndex(where: { $0["id"] == .string(id) }) else { return nil }
            var row = sessions[idx]
            if let title { row["title"] = .string(title); row[ConversationSubject.followsKey] = .bool(false) }
            sessions[idx] = row
            return row
        }
        guard let updated else {
            throw NSError(domain: "NativeAgent", code: -404,
                          userInfo: [NSLocalizedDescriptionKey: "chat session \(id) not found"])
        }
        return try NativeAgentShared.ChatSession(row: updated)
    }
    @concurrent public nonisolated func archive(id: String, past: ChatSessionRetention.Past? = nil) async throws -> NativeAgentShared.ChatSession? {
        guard let row = try await ChatSessionRetention.archiveSession(id: id, past: past, dataRoot: dataRoot) else { return nil }
        StandingTranscripts.letGo(id, dataRoot: dataRoot)
        forgetInWindow(id)
        return try NativeAgentShared.ChatSession(row: row)
    }
    private nonisolated func forgetInWindow(_ session: String) {
        do { try WindowPicture.forgetConversation(session, dataRoot: dataRoot) }
        catch { nativeLog("TranscriptsFacade: the window's picture of \(session) was not removed: \(error.localizedDescription)") }
    }
    @concurrent public nonisolated func clear(sessionId: String) async throws {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else {
            throw NSError(
                domain: "NativeAgentChatSession",
                code: 400,
                userInfo: [NSLocalizedDescriptionKey: "Cannot clear chat messages: invalid chat session id"]
            )
        }
        let messagesPath = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("messages", isDirectory: true)
            .appendingPathComponent("\(safeSessionId).jsonl")
        let sessionsPath = DataRootPaths.chatSessionIndex(in: dataRoot)
        let usagePath = DataRootPaths.chatDirectory(in: dataRoot)
            .appendingPathComponent("session_state", isDirectory: true)
            .appendingPathComponent(safeSessionId, isDirectory: true)
            .appendingPathComponent("provider_usage.json")
        let (usageBeforeClear, indexFailure) = try await DurableFiles.withFileLock(sessionsPath) {
            let rows = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath)
            guard let index = rows.firstIndex(where: { $0["id"] == .string(safeSessionId) }) else {
                throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "The conversation is unavailable."])
            }
            if ChatSessionIndexFile.isTranscriptGenerationExhausted(in: rows[index]) {
                nativeLog("TranscriptsFacade.clear: refusing to clear \(safeSessionId) — its transcript version is at Int64.max and cannot advance")
                throw ChatMessageClearError.transcriptVersionExhausted
            }
            return try await DurableFiles.withFileLock(messagesPath) { () -> (Data?, String?) in
                let usage: Data?
                do {
                    usage = try Data(contentsOf: usagePath)
                } catch CocoaError.fileReadNoSuchFile {
                    usage = nil
                }
                try DurableFiles.writeDataAtomicDurable(Data(), to: messagesPath)
                var cleared = rows
                cleared[index]["workOpening"] = nil
                cleared[index]["messageCount"] = .int(0)
                cleared[index]["firstMessageAt"] = .null
                cleared[index]["lastMessageAt"] = .null
                cleared[index]["lastMessagePreview"] = .null
                cleared[index]["updatedAt"] = .string(NativeTimestampFormat.plainZulu(Date()))
                ChatSessionIndexFile.bumpTranscriptGeneration(in: &cleared[index])
                do {
                    guard let version = ChatSessionIndexFile.transcriptVersion(at: messagesPath) else { throw CocoaError(.fileReadUnknown) }
                    cleared[index][ChatSessionIndexFile.acknowledgedTranscriptKey] = version
                    try ChatSessionIndexFile.write(cleared, to: sessionsPath)
                    return (usage, nil)
                } catch {
                    return (usage, error.localizedDescription)
                }
            }
        }
        StandingTranscripts.letGo(safeSessionId, dataRoot: dataRoot)
        forgetInWindow(safeSessionId)
        await MacChatFiles.shared.collect(dataRoot, cleared: safeSessionId)
        await publishClearedTranscript(safeSessionId)
        NotificationCenter.default.post(ChatTranscriptDidChange(sessionID: safeSessionId), subject: safeSessionId as NSString)
        try await settle { [dataRoot] in
            do {
                try await ExperienceStore.at(dataRoot).forgetMeetings(in: safeSessionId)
                if let usageBeforeClear {
                    let invalidated = try await DurableFiles.withFileLock(usagePath) {
                        let current: Data
                        do {
                            current = try Data(contentsOf: usagePath)
                        } catch CocoaError.fileReadNoSuchFile {
                            return false
                        }
                        guard current == usageBeforeClear else { return false }
                        try FileManager.default.removeItem(at: usagePath)
                        return true
                    }
                    if invalidated {
                        await MainActor.run {
                            NotificationCenter.default.post(LLMCallTraceRecorder.SessionUsageDidChange(sessionID: safeSessionId),
                                                            subject: safeSessionId as NSString)
                        }
                    }
                }
            } catch {
                let detail = [indexFailure, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
                throw ChatMessageClearError.transcriptClearedMetadataNotSaved(detail)
            }
            if let indexFailure { throw ChatMessageClearError.transcriptClearedMetadataNotSaved(indexFailure) }
        }
    }
}
