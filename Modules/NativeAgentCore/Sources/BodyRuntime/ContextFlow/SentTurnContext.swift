import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import NativeAgentShared
// Blueprint: | `SentTurnContext.swift` | Persist the exact sent context on the matching transcript row, with the time stamp and origin label its replay keeps and the recent-life lines delivery committed |

package struct SentTurnContext: Sendable {
    package static let metadataKey = "sentTurnContext"
    package let block: String
    let model: String
    let provider: String?
    package let userText: String?
    package var replay: Replay? = nil

    package struct Replay: Sendable {
        let stamp: String?
        let origin: String?
    }

    package init(block: String, model: String, provider: String?, userText: String?) {
        self.block = block; self.model = model; self.provider = provider; self.userText = userText
    }

    package init?(metadata: [String: JSONValue]?) {
        guard case .object(let value)? = metadata?[Self.metadataKey],
              case .string(let block)? = value["block"],
              case .string(let model)? = value["model"] else { return nil }
        self.block = block; self.model = model
        if case .string(let provider)? = value["provider"] { self.provider = provider } else { self.provider = nil }
        if case .string(let text)? = value["userText"] { self.userText = text } else { self.userText = nil }
        if case .object(let kept)? = value["replay"] {
            replay = Replay(stamp: kept["stamp"]?.stringValue, origin: kept["origin"]?.stringValue)
        }
    }

    private var json: JSONValue {
        var fields: [String: JSONValue] = ["block": .string(block), "model": .string(model),
                 "provider": provider.map(JSONValue.string) ?? .null,
                 "userText": userText.map(JSONValue.string) ?? .null]
        if let replay {
            fields["replay"] = .object(["stamp": replay.stamp.map(JSONValue.string) ?? .null,
                                        "origin": replay.origin.map(JSONValue.string) ?? .null])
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

    package static func lifeShown(in metadata: [String: JSONValue]?) -> [JSONValue] {
        metadata?[metadataKey]?.objectValue?["lifeShown"]?.arrayValue ?? []
    }

    package static func recordLifeShown(_ shown: [JSONValue], sessionID: String, runID: String, userMessageID: String?,
                                         dataRoot: URL?) async throws {
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw NSError(domain: "SentTurnContext", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid context transcript session."])
        }
        let path = (dataRoot ?? PersistenceCore.defaultDataRoot()).appendingPathComponent("chat/messages/\(safe).jsonl")
        try await DurableFiles.withFileLock(path) {
            let bytes = try Data(contentsOf: path)
            guard let updated = try ContactThread.editingRow(in: bytes, matching: { row in
                Self.matches(row, runID: runID, userMessageID: userMessageID)
            }, replacement: { original in
                var row = original
                guard case .object(var metadata)? = row["metadata"], case .object(var sent)? = metadata[Self.metadataKey] else {
                    throw NSError(domain: "SentTurnContext", code: 4,
                        userInfo: [NSLocalizedDescriptionKey: "The user row carries no sent context to record delivered recent life on."])
                }
                sent["lifeShown"] = .array(Self.lifeShown(in: metadata) + shown)
                metadata[Self.metadataKey] = .object(sent)
                row["metadata"] = .object(metadata)
                return [.object(row)]
            }) else { return }
            try ContactThread.replace(updated, to: path)
        }
    }

    package static func matches(_ row: [String: JSONValue], runID: String, userMessageID: String?) -> Bool {
        guard row["role"] == .string("user") else { return false }
        if let userMessageID { return row["id"] == .string(userMessageID) }
        return row["runId"] == .string(runID)
    }

    private func persistMetadata(sessionID: String, runID: String, userMessageID: String?,
                                 row rendered: SessionHistoryPromptRenderer.Renderable?, dataRoot: URL?) async throws {
        guard let safe = NativeAgentChatSessionID.normalizedPathComponent(sessionID) else {
            throw NSError(domain: "SentTurnContext", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid context transcript session."])
        }
        let path = (dataRoot ?? PersistenceCore.defaultDataRoot()).appendingPathComponent("chat/messages/\(safe).jsonl")
        try await DurableFiles.withFileLock(path) {
            let bytes = try Data(contentsOf: path)
            guard let updated = try ContactThread.editingRow(in: bytes, matching: { row in
                Self.matches(row, runID: runID, userMessageID: userMessageID)
            }, replacement: { original in
                var row = original
                var metadata: [String: JSONValue]
                if case .object(let value)? = row["metadata"] { metadata = value }
                else if row["metadata"] == nil || row["metadata"] == .null { metadata = [:] }
                else {
                    throw NSError(domain: "SentTurnContext", code: 3,
                        userInfo: [NSLocalizedDescriptionKey: "The user row's metadata is unreadable; it was left unchanged."])
                }
                var sent = self
                if userMessageID == nil, let rendered, original["id"] == .string(rendered.messageID) {
                    sent.replay = Replay(stamp: rendered.stamp, origin: rendered.originLabel)
                } else {
                    sent.replay = SentTurnContext(metadata: metadata)?.replay
                }
                var kept = sent.json.objectValue ?? [:]
                let shown = Self.lifeShown(in: metadata)
                if !shown.isEmpty { kept["lifeShown"] = .array(shown) }
                metadata[Self.metadataKey] = .object(kept)
                row["metadata"] = .object(metadata)
                return [.object(row)]
            }) else { return }
            try ContactThread.replace(updated, to: path)
        }
    }
}
