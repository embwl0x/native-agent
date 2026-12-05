import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SessionIdentityTrace.swift` | Session identity events, mint sites and trace attribution |

/// Session identity emits through bounded, drop-on-backpressure `TurnTraceBus.fire` without awaiting observers or persistence. Resolutions outside a bound turn
/// still emit, stamped with `unboundTurnId`.
public enum SessionIdentityTrace {
    public static let kind = "session.identity"
    /// Bump the schema tag only for a breaking payload change.
    public static let schema = "session.identity.v1"
    public static let unboundTurnId = "unbound"

    public enum MintSite: String, Sendable, Equatable, CaseIterable {
        case telegramSessionStore = "telegram_session_store"
    }

    public enum Resolution: String, Sendable, Equatable, CaseIterable {
        case requested
        case mapped
        case minted
        /// Adopt a concurrent first message's identity under the same lock to avoid duplicate sessions.
        case adopted
    }

    public static func event(
        threadKey: String?,
        sessionId: String,
        surface: String,
        mintSite: MintSite,
        resolvedBy: Resolution,
        turnId: String? = nil,
        ts: Date = Date()
    ) -> TurnTraceEvent {
        var payload: [String: JSONValue] = [
            "schema": .string(schema),
            "sessionId": .string(sessionId),
            "surface": .string(surface),
            "mintSite": .string(mintSite.rawValue),
            "resolvedBy": .string(resolvedBy.rawValue),
        ]
        // A null threadKey records a site with no thread key; an absent field is missing evidence.
        payload["threadKey"] = threadKey.map(JSONValue.string) ?? .null
        return TurnTraceEvent(
            turnId: turnId ?? TurnTraceContext.turnId ?? unboundTurnId,
            ts: ts,
            kind: kind,
            sessionId: sessionId,
            surface: surface,
            destinationId: TurnTraceContext.destinationId,
            threadId: TurnTraceContext.threadId,
            payload: .object(payload),
            turn: nil
        )
    }

    public static func emit(
        threadKey: String?,
        sessionId: String,
        surface: String,
        mintSite: MintSite,
        resolvedBy: Resolution,
        on bus: TurnTraceBus? = nil
    ) {
        let trimmed = sessionId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        TurnTraceBus.fire(
            event(
                threadKey: threadKey,
                sessionId: trimmed,
                surface: surface,
                mintSite: mintSite,
                resolvedBy: resolvedBy
            ),
            on: bus ?? TurnTraceContext.bus ?? .shared
        )
    }
}
