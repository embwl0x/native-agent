import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `SentTurnContext.swift` | What a turn sent, kept as one note on its user row: the model, the exact words, and the time stamp and origin label its replay keeps, the short form a delivered document replays in once its exchange settles, and the recent-life lines delivery committed |

package struct SentTurnContext: Sendable {
    package static let metadataKey = "sentTurnContext"
    let model: String
    let provider: String?
    package private(set) var userText: String?
    private(set) var settledText: String? = nil
    package var replay: Replay? = nil

    package struct Replay: Sendable {
        let stamp: String?
        let origin: String?
    }

    package init(model: String, provider: String?, userText: String?) {
        self.model = model; self.provider = provider; self.userText = userText
    }

    package init?(metadata: [String: JSONValue]?) {
        guard case .object(let value)? = metadata?[Self.metadataKey],
              case .string(let model)? = value["model"] else { return nil }
        self.model = model
        if case .string(let provider)? = value["provider"] { self.provider = provider } else { self.provider = nil }
        if case .string(let text)? = value["userText"] { self.userText = text } else { self.userText = nil }
        settledText = userText == nil ? nil : value["settledText"]?.stringValue
        if case .object(let kept)? = value["replay"] {
            replay = Replay(stamp: kept["stamp"]?.stringValue, origin: kept["origin"]?.stringValue)
        }
    }

    private var json: JSONValue {
        var fields: [String: JSONValue] = ["model": .string(model)]
        fields["provider"] = provider.map(JSONValue.string)
        fields["userText"] = userText.map(JSONValue.string)
        fields["settledText"] = settledText.map(JSONValue.string)
        fields["replay"] = replay.map { replay in
            var kept: [String: JSONValue] = [:]
            kept["stamp"] = replay.stamp.map(JSONValue.string)
            kept["origin"] = replay.origin.map(JSONValue.string)
            return .object(kept)
        }
        return .object(fields)
    }

    package func persist(sessionID: String, runID: String, userMessageID: String? = nil,
                         replaying row: SessionHistoryPromptRenderer.Renderable?, dataRoot: URL?) async {
        do {
            try await persistMetadata(sessionID: sessionID, runID: runID, userMessageID: userMessageID, row: row, dataRoot: dataRoot)
        } catch {
            nativeLog("SentTurnContext: the sent context was not kept: %@", error.localizedDescription)
        }
    }

    static func settle(_ document: SettledDocuments.Document, sessionID: String, dataRoot: URL) async {
        @Sendable func awaits(_ row: HistoryChatMessage) throws -> Bool {
            guard matches(row, runID: document.runID, userMessageID: nil),
                  let sent = try row.opened()["metadata"]?.objectValue?[metadataKey]?.objectValue else { return false }
            return sent["userText"] == .string(document.whole) && sent["settledText"] == nil
        }
        do {
            let settled = try await updateRow(sessionID: sessionID, dataRoot: dataRoot, matching: awaits) { row in
                guard case .object(var metadata)? = row["metadata"], case .object(var sent)? = metadata[metadataKey] else { return }
                sent["settledText"] = .string(document.short)
                metadata[metadataKey] = .object(sent)
                row["metadata"] = .object(metadata)
            }
            if !settled { nativeLog("SentTurnContext: a document stays whole in its chat; its row holds no matching text") }
        } catch {
            nativeLog("SentTurnContext: a document stays whole in its chat: %@", error.localizedDescription)
        }
    }

    static func matches(_ row: HistoryChatMessage, runID: String, userMessageID: String?) -> Bool {
        row.role == "user" && (userMessageID.map { row.savedMessageID == $0 } ?? (row.savedRunID == runID))
    }

    private func persistMetadata(sessionID: String, runID: String, userMessageID: String?,
                                 row rendered: SessionHistoryPromptRenderer.Renderable?, dataRoot: URL?) async throws {
        _ = try await Self.updateRow(sessionID: sessionID, dataRoot: dataRoot,
                                     matching: { Self.matches($0, runID: runID, userMessageID: userMessageID) }) { row in
            var metadata: [String: JSONValue]
            if case .object(let value)? = row["metadata"] { metadata = value }
            else if row["metadata"] == nil || row["metadata"] == .null { metadata = [:] }
            else {
                throw NSError(domain: "SentTurnContext", code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "The user row's metadata is unreadable; it was left unchanged."])
            }
            var sent = self
            let held = SentTurnContext(metadata: metadata)
            if let held, held.userText != nil, row["runId"] != .string(runID) {
                (sent.userText, sent.settledText) = (held.userText, held.settledText)
            }
            if userMessageID == nil, let rendered, row["id"] == .string(rendered.messageID) {
                sent.replay = Replay(stamp: rendered.stamp, origin: rendered.originLabel)
            } else {
                sent.replay = held?.replay
            }
            metadata[Self.metadataKey] = sent.json
            row["metadata"] = .object(metadata)
        }
    }

    private static func updateRow(sessionID: String, dataRoot: URL?, matching: @Sendable (HistoryChatMessage) throws -> Bool,
                                  edit: @Sendable (inout [String: JSONValue]) throws -> Void) async throws -> Bool {
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw NSError(domain: "SentTurnContext", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid context transcript session."])
        }
        let path = (dataRoot ?? PersistenceCore.defaultDataRoot()).appendingPathComponent("chat/messages/\(safe).jsonl")
        return try await DurableFiles.withFileLock(path) {
            let saved = try await StandingTranscripts.saved(at: path)
            guard let row = try saved.rows.last(where: matching) else { return false }
            try await saved.note(over: row, edit)
            return true
        }
    }
}
