import NativeAgentShared
import PersistenceCore
import Foundation
import MindCore
import MacNerves
// Blueprint: | `AttentionOrigin.swift` | Carry the source attribution for an attention delivery |

public struct AttentionOrigin: Sendable, Equatable, Codable {
    public let surface: AttentionSurface
    /// Carried in the push payload so a tap opens the fact's own conversation.
    public let sessionId: String?
    public let destinationId: String?
    public let threadId: String?

    public init(
        surface: AttentionSurface,
        sessionId: String? = nil,
        destinationId: String? = nil,
        threadId: String? = nil
    ) {
        self.surface = surface
        self.sessionId = sessionId.trimmedNonEmpty
        self.destinationId = destinationId.trimmedNonEmpty
        self.threadId = threadId.trimmedNonEmpty
    }

    public init?(replyRoute: ChatToolSessionContext.ReplyRoute?, sessionId: String? = nil) {
        guard let replyRoute,
              let surface = AttentionSurface(rawValue: replyRoute.surface.lowercased())
        else { return nil }
        self.init(
            surface: surface,
            sessionId: sessionId,
            destinationId: replyRoute.destinationId,
            threadId: replyRoute.threadId
        )
    }

    public init?(approval: ApprovalRecord) throws {
        guard let payload = approval.payload.objectValue,
              payload["kind"] == .string("chat_tool_approval") || payload["kind"] == .string("agent_acp_live_approval"),
              let value = payload["origin"] else { return nil }
        guard let origin = value.objectValue, let raw = origin["surface"]?.stringValue else {
            throw CocoaError(.fileReadCorruptFile)
        }
        // A supported conversation surface is required for a return route; peer and job surfaces have no user transport here.
        guard let surface = AttentionSurface(rawValue: raw) else { return nil }
        func optional(_ key: String) throws -> String? {
            guard let value = origin[key], value != .null else { return nil }
            guard let string = value.stringValue else { throw CocoaError(.fileReadCorruptFile) }
            return string
        }
        self.init(surface: surface, sessionId: try optional("sessionId"),
                  destinationId: try optional("destinationId"), threadId: try optional("threadId"))
    }

    /// Mac and iOS conversations are payload labels: background actors cannot reply into them.
    var canReturnToConversation: Bool {
        guard let destinationId, !destinationId.isEmpty else { return false }
        switch surface {
        case .telegram, .slack: return true
        case .chat, .ios: return false
        }
    }
}
