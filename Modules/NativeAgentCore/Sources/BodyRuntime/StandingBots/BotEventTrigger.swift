import Foundation
// Blueprint: | `BotEventTrigger.swift` | Slack helper triggers, incoming event identity and matching. |

/// Reuse the socket-mode listener so trigger admission needs no separate event loop.
public enum BotEventSource: String, Codable, Sendable, CaseIterable {
    case slack

    public var label: String { "Slack" }
}

/// Store Slack channel IDs because incoming events cannot resolve names.
public struct BotEventTrigger: Codable, Equatable, Sendable {
    public var source: BotEventSource
    public var filter: String
    public var keyword: String?

    public init(source: BotEventSource, filter: String, keyword: String? = nil) {
        self.source = source
        self.filter = filter
        let trimmed = keyword?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.keyword = (trimmed?.isEmpty ?? true) ? nil : trimmed
    }

    public var label: String {
        let base = "\(source.label) · \(filter.trimmingCharacters(in: .whitespacesAndNewlines))"
        guard let keyword else { return base }
        return base + " · \(keyword)"
    }

    /// Slack delivers IDs without name resolution; storing a name would silently prevent matching.
    public static func isChannelID(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard text.count >= 8, let first = text.first, "CGD".contains(first) else { return false }
        return text.allSatisfy { $0.isNumber || ($0.isLetter && $0.isUppercase) }
    }

    func wants(_ event: BotIncomingEvent) -> Bool {
        guard filter.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(
            event.target.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame else { return false }
        if let keyword {
            guard event.text.lowercased().contains(keyword.lowercased()) else { return false }
        }
        return true
    }
}

public struct BotIncomingEvent: Sendable, Equatable {
    public let id: String
    public let source: BotEventSource
    public let target: String
    public let text: String
    public let verifiedUserID: String

    public var summary: String { "\(source.label) message in \(target): " + String(text.prefix(200)) }
    public var provenance: BotEventProvenance { .init(source: source, verifiedChatID: target, verifiedUserID: verifiedUserID) }

    public init(id: String, source: BotEventSource, target: String, text: String, verifiedUserID: String) {
        self.id = id
        self.source = source
        self.target = target
        self.text = text
        self.verifiedUserID = verifiedUserID
    }
}
