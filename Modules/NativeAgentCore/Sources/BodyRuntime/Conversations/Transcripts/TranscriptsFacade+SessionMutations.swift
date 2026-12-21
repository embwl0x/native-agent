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
// Blueprint: | `TranscriptsFacade+SessionMutations.swift` | Canonical session creation, archive and generation-checked clearing |
extension TranscriptsFacade {
    @concurrent public nonisolated func create(title: String, sourceKey: String? = nil,
        enforcingRetention: Bool = true) async throws -> NativeAgentShared.ChatSession {
        let dataRoot = self.dataRoot
        let id = UUID().uuidString
        let now = ISO8601DateFormatter().string(from: Date())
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
        let rowToInsert = sessionRow
        let sessionsPath = DataRootPaths.chatSessionIndex(in: self.dataRoot)
        try await DurableFiles.withFileLock(sessionsPath) {
            var sessions = try ChatSessionIndexFile.loadObjectRowsForMutation(at: sessionsPath)
            sessions.insert(rowToInsert, at: 0)
            try ChatSessionIndexFile.write(sessions, to: sessionsPath)
            guard enforcingRetention else { return }
            ChatSessionRetention.enforceBestEffort(
                dataRoot: dataRoot,
                rows: sessions,
                now: Date(),
                context: "TranscriptsFacade.create"
            )
        }
        return try NativeAgentShared.ChatSession(row: sessionRow)
    }
    @concurrent public nonisolated func update(id: String, title: String?) async throws -> NativeAgentShared.ChatSession {
        let sessionsPath = DataRootPaths.chatSessionIndex(in: dataRoot)
        let updated: [String: JSONValue]? = try await ChatSessionIndexFile.mutate(at: sessionsPath) { sessions in
            guard let idx = sessions.firstIndex(where: { $0["id"] == .string(id) }) else { return nil }
            var row = sessions[idx]
            if let title { row["title"] = .string(title) }
            sessions[idx] = row
            return row
        }
        guard let updated else {
            throw NSError(domain: "NativeAgent", code: -404,
                          userInfo: [NSLocalizedDescriptionKey: "chat session \(id) not found"])
        }
        return try NativeAgentShared.ChatSession(row: updated)
    }
    @concurrent public nonisolated func archive(id: String) async throws -> NativeAgentShared.ChatSession? {
        try await ChatSessionRetention.archiveSession(id: id, dataRoot: dataRoot)
            .map(NativeAgentShared.ChatSession.init(row:))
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
                try ContactThread.replace(Data(), to: messagesPath)
                var cleared = rows
                cleared[index]["messageCount"] = .int(0)
                cleared[index]["firstMessageAt"] = .null
                cleared[index]["lastMessageAt"] = .null
                cleared[index]["lastMessagePreview"] = .null
                cleared[index]["updatedAt"] = .string(ISO8601DateFormatter().string(from: Date()))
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
        await publishClearedTranscript(safeSessionId)
        try await settle {
            do {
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
