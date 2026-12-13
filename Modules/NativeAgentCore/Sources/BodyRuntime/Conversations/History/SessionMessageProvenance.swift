import Foundation
import NativeAgentShared
// Blueprint: | `SessionMessageProvenance.swift` | Preserve session-message identity, location and provenance |

public enum SessionMessageProvenance: Sendable, Equatable {
    case localUser, telegram, slack, iPhone, scheduled, automated, unknown

    public var isHuman: Bool {
        switch self {
        case .localUser, .telegram, .slack, .iPhone: true
        case .scheduled, .automated, .unknown: false
        }
    }

    public static func make(role: String, source: String?, hasEnvelope: Bool, surface: String?, agent: String?) -> SessionMessageProvenance? {
        guard role.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "user" else {
            return nil
        }
        let recorded: String
        if hasEnvelope {
            recorded = normalized(surface) ?? "unreadable"
        } else {
            guard let fromSource = normalized(source) else { return .unknown }
            recorded = ChatThreadKind.surface(transcriptSource: fromSource)
        }

        switch recorded {
        case "chat":
            return normalized(agent) == nil ? .localUser : .automated
        case "telegram":
            guard humanTransportHasNoAgent(hasEnvelope: hasEnvelope, agent: agent) else { return .automated }
            return .telegram
        case "slack":
            guard humanTransportHasNoAgent(hasEnvelope: hasEnvelope, agent: agent) else { return .automated }
            return .slack
        case "ios":
            guard humanTransportHasNoAgent(hasEnvelope: hasEnvelope, agent: agent) else { return .automated }
            return .iPhone
        case "scheduler":
            return .scheduled
        default:
            return .automated
        }
    }

    private static func humanTransportHasNoAgent(
        hasEnvelope: Bool, agent: String?
    ) -> Bool {
        guard hasEnvelope else { return false }
        return normalized(agent) == nil
    }

    private static func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? nil : trimmed
    }
}
