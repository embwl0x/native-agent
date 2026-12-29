import Foundation
@_exported import NativeAgentShared
import PersistenceCore
import MindCore
import SenseCore
// Blueprint: | `ChatMessage.swift` | Checked transcript codec and shared chat protocol conformances. Saved, live and drawn copies share the same metadata until edited |

public struct ChatMessage: Identifiable, Codable, Hashable, Sendable {
    public var id: String = UUID().uuidString
    public var sessionId: String? = nil
    public var role: String = "assistant"
    public var content: String = ""
    public var createdAt: String = NativeTimestampFormat.plainZulu(Date())
    public var runId: String? = nil
    public var source: String? = nil
    private final class Details: Encodable, Equatable, Sendable {
        let value: ChatMessageMetadata

        init(_ value: ChatMessageMetadata) { self.value = value }

        static func == (lhs: Details, rhs: Details) -> Bool { lhs === rhs || lhs.value == rhs.value }

        func encode(to encoder: Encoder) throws { try value.encode(to: encoder) }
    }
    private var details: Details?
    public var metadata: ChatMessageMetadata? {
        get { details?.value }
        set { details = newValue.map(Details.init) }
    }
    public private(set) var retryFacts: [String: JSONValue] = [:]
    public var inlineCards: [TranscriptReadout.Card] = []
    private enum CodingKeys: String, CodingKey {
        case id, sessionId, role, content, createdAt, runId, source, details = "metadata"
    }
    public func hash(into hasher: inout Hasher) {
        hasher.combine(id); hasher.combine(sessionId); hasher.combine(role)
        hasher.combine(content); hasher.combine(createdAt); hasher.combine(runId)
        hasher.combine(source); hasher.combine(metadata)
    }

    public init(
        id: String = UUID().uuidString,
        sessionId: String? = nil,
        role: String = "assistant",
        content: String = "",
        createdAt: String = NativeTimestampFormat.plainZulu(Date()),
        runId: String? = nil,
        source: String? = nil,
        metadata: ChatMessageMetadata? = nil
    ) {
        self.id = id
        self.sessionId = sessionId
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.runId = runId
        self.source = source
        self.metadata = metadata
    }

    public init(row o: [String: JSONValue]) throws {
        let row = try JSONRow(.object(o))
        self.id = try row.string("id")
        self.sessionId = try row.optionalString("sessionId")
        self.content = try row.string("content")
        self.createdAt = try row.string("createdAt")
        let decodedRole = try row.string("role")
        guard !id.isEmpty, !createdAt.isEmpty, !decodedRole.isEmpty else {
            throw NSError(domain: "NativeAgent.ChatHistory", code: 422, userInfo: [
                NSLocalizedDescriptionKey: """
                    A saved message has an empty id, role or createdAt. Repair the original transcript row; its identity and authorship cannot be guessed.
                    """
            ])
        }
        self.runId = try row.optionalString("runId")
        self.source = try row.optionalString("source")

        switch o["metadata"] {
        case nil, .null?:
            self.metadata = nil
        case .object(let fields)?:
            for key in [ExchangeLineage.Receipt.key, "awaitingConsumption", "questionRunId", "earlierRunIds"] where fields[key] != nil {
                retryFacts[key] = fields[key]
            }
            self.metadata = try JSONValue.object(fields).decoded(as: ChatMessageMetadata.self)
        default:
            var unreadable = ChatMessageMetadata()
            unreadable.origin = ChatMessageOriginMetadata(surface: "unreadable")
            unreadable.envelope = ChatMessageOriginMetadata(surface: "unreadable")
            self.metadata = unreadable
        }

        let normalizedRole = decodedRole
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if self.metadata?.origin != nil, normalizedRole != "user" {
            self.role = "user"
        } else {
            self.role = decodedRole
        }
    }

    public init(from decoder: Decoder) throws {
        guard case .object(let o) = try JSONValue(from: decoder) else {
            throw DecodingError.typeMismatch(
                ChatMessage.self,
                .init(codingPath: decoder.codingPath, debugDescription: "A chat message is a JSON object.")
            )
        }
        try self.init(row: o)
    }
}

extension ChatMessage: MacChatRetryMessage {
    public var retryAttribution: MessageAttribution? {
        if metadata?.attribution?.speaker == .owner, metadata?.origin != nil { return .unknown }
        return metadata?.attribution
    }
    public var retryOrigin: ChatMessageOrigin? {
        guard let recorded = metadata?.origin else { return nil }
        var origin = ChatMessageOrigin(surface: recorded.surface ?? "unreadable", agent: recorded.agent,
            authored: recorded.authored.flatMap(ChatMessageAuthorship.init(rawValue:))
                ?? (recorded.agent == nil ? nil : .agent))
        origin.peerSources = recorded.peerSources
        if origin.peerSources == nil, origin.authored == .agent, recorded.agent != "self" {
            origin.peerSources = [recorded.agent ?? "an agent"]
        }
        if let elevated = recorded.elevatedPeerSources {
            origin.peerSources = Array(Set((origin.peerSources ?? []) + elevated)).sorted()
        }
        return origin
    }
    public var retryAttachments: [PersistedAttachment] { metadata?.attachments ?? [] }
    public var retryUserRowPersisted: Bool? { metadata?.syntheticUserRowPersisted }
    public var retryInputHadAttachments: Bool? { metadata?.syntheticInputHadAttachments }
}

extension ChatMessage: ChatTurnFailureMessage {}

extension ChatMessage {
    public var macChatPartial: Bool { metadata?.partial == true }
    public var macChatCancelled: Bool { metadata?.cancelled == true }
}
