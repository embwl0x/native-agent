import Foundation
// Blueprint: | `ChatThreadKind.swift` | Chat thread classification and surface routing |

/// What KIND of conversation a chat session row is — recorded on the session index row by its creator. Readers use `SessionConversation` in
/// Transcripts, never the ID's shape. Rows without a kind still read by their source. Only its owner may correct a session's conversation kind.
/// Anchoring is a temporary role (`ConversationAnchorPin`), not a conversation kind. A row whose kind nothing proves stays `unclassified` until an owner classifies it.
public enum ChatThreadKind: String, Sendable, Equatable, CaseIterable, Codable {
    case direct
    /// Other people may be present, so a Slack channel or thread is not a private conversation.
    case channel
    /// The user may join an agent/helper conversation without changing its ownership.
    case agent
    case builder
    case ephemeral
    /// Neither a recorded kind, a creator key nor the source proves who the conversation is with.
    case unclassified

    public var isPersonConversation: Bool { self == .direct }
    public var isPeerConversation: Bool { self == .agent }
    public var isOwnWork: Bool { self == .builder }

    public static func parse(_ raw: String?) -> ChatThreadKind? {
        guard let raw else { return nil }
        return ChatThreadKind(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// Creator-owned keys correct conversation kinds without guessing from session-ID spelling or the last message surface.
    public static func creatorDeclaration(source: String?, sourceKey: String?) -> ChatThreadKind? {
        guard let source, let sourceKey else { return nil }
        let fields = sourceKey.split(separator: ":", omittingEmptySubsequences: false)
        switch source {
        case "telegram":
            guard (fields.count == 2 || fields.count == 3), fields[0] == "telegram",
                  let chat = Int64(fields[1]), chat != 0 else { return nil }
            if fields.count == 3 {
                guard let topic = Int64(fields[2]), topic > 0 else { return nil }
                return .channel
            }
            return chat > 0 ? .direct : .channel
        case "slack":
            guard (fields.count == 3 && fields[0] == "conversation")
                    || (fields.count == 4 && fields[0] == "thread"),
                  !fields[1].isEmpty, let prefix = fields[2].first,
                  "DCG".contains(prefix) else { return nil }
            return prefix == "D" ? .direct : .channel
        default: return nil
        }
    }

    /// The kind implied by a session row's `source`, used when a row is read without a kind. Deliberately conservative: it classifies only what the
    /// source actually proves. Mixed-purpose transports need a recorded kind or creator key; their source alone proves neither a private chat nor a
    /// room.
    public static func inferred(fromSource source: String) -> ChatThreadKind {
        switch normalizedSource(source) {
        case "ios", "app": return .direct
        case "bot", "agent-bridge": return .agent
        case "resident-wake", "builder", "worker": return .builder
        default: return .unclassified
        }
    }

    public static func normalizedSource(_ raw: String) -> String {
        TextNormalization.trimmedLowercased(raw)
    }

    /// The source a turn surface writes on its rows. Surfaces are a separate vocabulary: this Mac's chat surface is `chat` and its rows are `app`;
    /// every other surface (ios, telegram, slack, bot, agent-bridge, …) names its rows with its own word.
    public static func transcriptSource(surface: String) -> String {
        let surface = normalizedSource(surface)
        return surface == "chat" ? "app" : surface
    }

    public static func surface(transcriptSource source: String) -> String {
        let source = normalizedSource(source)
        return source == "app" ? "chat" : source
    }
}
