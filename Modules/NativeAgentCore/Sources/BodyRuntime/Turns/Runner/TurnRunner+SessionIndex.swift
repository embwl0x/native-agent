import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import NativeAgentShared
import DeskCore
// Blueprint: | `TurnRunner+SessionIndex.swift` | Publish session titles, counts and transcript generations |

extension TurnRunner {
    func syncSessionIndex(
        sessionId: String,
        role: String,
        content: String,
        timestamp: String,
        messagesPath: URL,
        source: String,
        metadata: [String: JSONValue]?,
        turn: Turn
    ) async throws {
        let dataRoot = self.dataRoot
        let normalizedRole = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let envelope = turn.envelope
        let contactName: String? = if normalizedRole == "user", envelope?.commandSignatureVerified == true,
            let id = envelope?.verifiedUserId {
            (try? AgentPeerStore(dataRoot: dataRoot).list())?.first(where: { $0.id == id })?.name
        } else { nil }
        let conversation = envelope?.verifiedUserId.flatMap { id -> (peer: String, id: String)? in
            let prefix = ChatSessionRetention.contactSessionPrefix(owner: id)
            return contactName != nil && sessionId.hasPrefix(prefix) ? (id, String(sessionId.dropFirst(prefix.count))) : nil
        }
        let takenName = conversation.flatMap { held in
            (try? AgentConversationStore(dataRoot: dataRoot).records()).flatMap {
                AgentConversationStore.takenName(held.id, agent: "peer:" + held.peer, in: $0)
            }
        }
        let callerName = contactName.flatMap { name in
            conversation.flatMap { ContactCaller(conversation: $0.id, peer: $0.peer)?.name(contact: name) }
        }
        let title: String? = if normalizedRole == "user" {
            takenName ?? callerName ?? contactName ?? Self.peerBridgeTitle(content: content, source: source, metadata: metadata)
                ?? Self.titleText(preview: Self.previewText(content))
        } else { nil }
        let sourceKey = Self.sessionSourceKey(source: source, turn: turn)
        let continuity: [String: JSONValue]? = {
            guard normalizedRole == "user", PeerDataTaint.abilityWriteCheck(turn: turn) == nil,
                  source != "ios" || envelope?.commandSignatureVerified == true,
                  case .object(let binding)? = ConversationHistory.continuityBinding(
                    role: normalizedRole, metadata: metadata) else { return nil }
            return binding
        }()
        let continuityParticipant: String? = if case .string(let value)? = continuity?["participant"] { value } else { nil }
        let continuityScope: String? = if case .string(let value)? = continuity?["scope"] { value } else { nil }
        try await ChatSessionIndexFile.recordMessage(
            sessionId: sessionId, role: normalizedRole, source: source, sourceKey: sourceKey, kind: turn.rows.threadKind,
            ownedSessionID: turn.rows.ownedSessionID,
            timestamp: timestamp, syncedAt: NativeTimestampFormat.fractionalZulu(clock()),
            title: title, titleNamed: takenName != nil, continuityParticipant: continuityParticipant, continuityScope: continuityScope,
            dataRoot: dataRoot, messagesPath: messagesPath
        ) { path in
            let saved = try await StandingTranscripts.saved(at: path), written = saved.transcript?.written ?? 0
            let last = saved.rows.last {
                let role = JSONValue.string($0.role).trimmedString?.lowercased()
                return role == "user" || role == "assistant"
            }?.row.line
            guard let last, !last.id.isEmpty, last.provenanceFailure == nil else { return (written, "", nil) }
            return (written, Self.previewText(last.text), last.stamp)
        }
    }

    func bumpSessionTranscriptGeneration(sessionId: String) async {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return }
        do {
            try await ChatSessionIndexFile.recordTranscriptRewrite(
                sessionID: safeSessionId, dataRoot: dataRoot, countMessages: StandingTranscripts.count(at:))
        } catch {
            nativeLog("ChatOrchestrationClient: transcript generation bump failed: \(error)")
        }
    }

    nonisolated static func previewText(_ raw: String) -> String {
        let trimmed = TurnTraceRedactor.redactText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let collapsed = trimmed
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        return String(collapsed.prefix(180))
    }

    private nonisolated static func peerBridgeTitle(content: String, source: String, metadata: [String: JSONValue]?) -> String? {
        guard metadata?["attribution"] == nil, PeerTurnEffectPolicy.isPeerBridge(surface: source),
              let name = PeerTurnEffectPolicy.peerName(inTurnHeader: content)
        else { return nil }
        return "\(name) · bridge"
    }

    nonisolated static func titleText(preview: String) -> String {
        guard !preview.isEmpty else { return ChatSession.placeholderTitle }
        return String(preview.prefix(60))
    }

    private nonisolated static func sessionSourceKey(source: String, turn: Turn) -> String? {
        if let bound = turn.envelope?.deliveryRoute?.sourceKey?
            .trimmingCharacters(in: .whitespacesAndNewlines), !bound.isEmpty {
            return bound
        }
        if let route = turn.replyRoute?.sourceKey?
            .trimmingCharacters(in: .whitespacesAndNewlines), !route.isEmpty {
            return route
        }
        return source == "app" ? "app" : nil
    }
}
