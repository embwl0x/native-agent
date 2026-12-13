import Foundation
// Blueprint: | `ChatThreadKind.swift` | Chat thread classification and surface routing |

public enum ChatThreadKind: String, Sendable, Equatable, CaseIterable, Codable {
    case direct
    case channel
    case agent
    case builder
    case ephemeral
    case unclassified

    public var isPersonConversation: Bool { self == .direct }
    public var isPeerConversation: Bool { self == .agent }
    public var isOwnWork: Bool { self == .builder }

    public static func parse(_ raw: String?) -> ChatThreadKind? {
        guard let raw else { return nil }
        return ChatThreadKind(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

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

    public static func transcriptSource(surface: String) -> String {
        let surface = normalizedSource(surface)
        return surface == "chat" ? "app" : surface
    }

    public static func surface(transcriptSource source: String) -> String {
        let source = normalizedSource(source)
        return source == "app" ? "chat" : source
    }
}
