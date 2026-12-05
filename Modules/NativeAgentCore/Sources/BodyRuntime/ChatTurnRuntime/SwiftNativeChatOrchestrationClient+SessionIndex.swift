import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
import MindCore
import NativeAgentShared
import DeskCore
// Blueprint: | `SwiftNativeChatOrchestrationClient+SessionIndex.swift` | Publish session titles, counts and transcript generations |

extension SwiftNativeChatOrchestrationClient {
    func syncSessionIndex(
        sessionId: String,
        role: String,
        content: String,
        timestamp: String,
        messagesPath: URL,
        source: String,
        metadata: [String: JSONValue]?,
        stamp: TranscriptRowStamp,
        turn: Turn
    ) async throws {
        let dataRoot = self.dataRoot
        let normalizedRole = role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let preview = Self.previewText(content)
        let envelope = turn.envelope
        let contactName: String? = if envelope?.commandSignatureVerified == true,
            let id = envelope?.verifiedUserId {
            (try? AgentPeerStore(dataRoot: dataRoot).list())?.first(where: { $0.id == id })?.name
        } else { nil }
        let callerName = contactName.flatMap { name in
            envelope?.verifiedUserId.flatMap { id -> String? in
                let prefix = ChatSessionRetention.contactSessionPrefix(owner: id)
                guard sessionId.hasPrefix(prefix) else { return nil }
                return ContactCaller(conversation: String(sessionId.dropFirst(prefix.count)), peer: id)?.name(contact: name)
            }
        }
        let title = normalizedRole == "user"
            ? (callerName ?? contactName ?? Self.peerBridgeTitle(content: content, source: source) ?? Self.titleText(content))
            : nil
        let sourceKey = Self.sessionSourceKey(source: source, turn: turn)
        // Continuity is user-bound, never inferred from a title, allowlist,
        // or storage key. A paired phone and this Mac belong to the operator;
        // remote senders remain in their transport's identity namespace.
        let continuity: [String: JSONValue]? = {
            guard normalizedRole == "user", PeerDataTaint.abilityWriteCheck(turn: turn) == nil,
                  source != "ios" || envelope?.commandSignatureVerified == true
                    || turn.envelope?.commandSignatureVerified == true,
                  case .object(let binding)? = ConversationHistory.continuityBinding(
                    role: normalizedRole, metadata: metadata) else { return nil }
            return binding
        }()
        let continuityParticipant: String? = if case .string(let value)? = continuity?["participant"] { value } else { nil }
        let continuityScope: String? = if case .string(let value)? = continuity?["scope"] { value } else { nil }
        try await ChatSessionIndexFile.recordMessage(
            sessionId: sessionId, role: normalizedRole, source: source, sourceKey: sourceKey, kind: turn.rows.threadKind,
            ownedSessionID: turn.rows.ownedSessionID,
            timestamp: timestamp, syncedAt: NativeTimestampFormat.fractionalZulu(clock()), preview: preview, stamp: stamp,
            title: title, continuityParticipant: continuityParticipant, continuityScope: continuityScope,
            dataRoot: dataRoot, messagesPath: messagesPath, countMessages: { try ChatTranscriptLineCountCache.shared.count(at: $0, recount: Self
                .countJSONLLines(at:)) },
            clock: clock)
    }

    /// Record transcript rewrites through the index owner; display-ordering failures cannot fail an already durable turn.
    func bumpSessionTranscriptGeneration(sessionId: String) async {
        guard let safeSessionId = NativeAgentChatSessionID.normalizedPathComponent(sessionId) else { return }
        do {
            try await ChatSessionIndexFile.recordTranscriptRewrite(
                sessionID: safeSessionId, dataRoot: dataRoot, countMessages: Self.countJSONLLines(at:))
        } catch {
            nativeLog("ChatOrchestrationClient: transcript generation bump failed: \(error)")
        }
    }

    nonisolated static func countJSONLLines(at path: URL) throws -> Int {
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: path) }
        catch let error as CocoaError where error.isFileAbsent { return 0 }
        defer { try? handle.close() }
        var count = 0
        var lineHasContent = false
        while true {
            guard let chunk = try handle.read(upToCount: 256 * 1024),
                  !chunk.isEmpty else { break }
            for byte in chunk {
                if byte == 0x0A {
                    if lineHasContent { count += 1 }
                    lineHasContent = false
                } else if byte != 0x0D && byte != 0x20 && byte != 0x09 {
                    lineHasContent = true
                }
            }
        }
        if lineHasContent { count += 1 }
        return count
    }

    /// The one preview of a spoken row: the index writer and the launch reconciler both read it, so a row the reconciler rereads agrees.
    nonisolated static func previewText(_ raw: String) -> String {
        // Redact the whole text before cutting it: a title or preview syncs to the phone apart from the redacted transcript.
        let trimmed = TurnTraceRedactor.redactText(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let collapsed = trimmed
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\t", with: " ")
        return String(collapsed.prefix(180))
    }

    private nonisolated static func peerBridgeTitle(content: String, source: String) -> String? {
        guard PeerTurnEffectPolicy.isPeerBridge(surface: source),
              let name = PeerTurnEffectPolicy.peerName(inTurnHeader: content)
        else { return nil }
        return "\(name) · bridge"
    }

    private nonisolated static func titleText(_ raw: String) -> String {
        let preview = previewText(raw)
        guard !preview.isEmpty else { return "New Chat" }
        return String(preview.prefix(60))
    }

    /// Use the bound envelope/reply route's sourceKey, or local `app`; never infer identity from a session ID.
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
