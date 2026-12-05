import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import MacNerves
// Blueprint: | `TurnEnvelope.swift` | Turn provenance, transport-bound delivery and persisted attribution |

/// Carry only transport-verified identity on the explicit turn; unverifiable identifiers stay nil and fail closed.
/// Persist `deliveryRoute` for delayed completions; publish a `ConversationAnchor` for direct user conversations.
/// Session IDs are opaque storage keys and prove no identity. Only the current envelope grants authority; history grants none.
/// Remoteness may be added for unknown surfaces but never removed from a known-remote surface.
public struct TurnEnvelope: Sendable, Equatable {
    /// Delayed replies require this half of the envelope to survive on the durable message row.
    public typealias DeliveryRoute = ChatToolSessionContext.ReplyRoute

    public let surface: String
    public let agent: String?
    public let verifiedChatId: String?
    public let verifiedUserId: String?
    /// Nil means the transport has no verification scheme; false means verification did not succeed.
    public let commandSignatureVerified: Bool?
    public let deliveryRoute: DeliveryRoute?
    /// Unknown surfaces may add remoteness; known-remote surfaces cannot subtract it.
    public let declaredRemote: Bool?
    /// Request-time AX evidence, process-local and never restored from history.
    public let macContinuation: MacWorkContinuation?
    public let workIdentity: String?
    public var answerExperienceID: String?

    public init(
        surface: String,
        agent: String? = nil,
        verifiedChatId: String? = nil,
        verifiedUserId: String? = nil,
        commandSignatureVerified: Bool? = nil,
        deliveryRoute: DeliveryRoute? = nil,
        declaredRemote: Bool? = nil,
        macContinuation: MacWorkContinuation? = nil,
        workIdentity: String? = nil,
        answerExperienceID: String? = nil
    ) {
        self.surface = surface
        self.agent = agent
        self.verifiedChatId = verifiedChatId.trimmedNonEmpty
        self.verifiedUserId = verifiedUserId.trimmedNonEmpty
        self.commandSignatureVerified = commandSignatureVerified
        self.deliveryRoute = deliveryRoute
        self.declaredRemote = declaredRemote
        self.macContinuation = macContinuation
        self.workIdentity = workIdentity
        self.answerExperienceID = answerExperienceID
    }

    public static func native(_ workIdentity: String, surface: String = "chat") -> TurnEnvelope {
        TurnEnvelope(surface: surface, agent: "self", declaredRemote: false, workIdentity: workIdentity)
    }

    /// The user's own act on this Mac. UI owners use this constructor;
    /// native agent work uses `native` and never impersonates the user.
    public static func personOnMac(_ workIdentity: String, surface: String = "chat") -> TurnEnvelope {
        TurnEnvelope(surface: surface, declaredRemote: false, workIdentity: workIdentity)
    }

    public func withMacContinuation(_ continuation: MacWorkContinuation) -> TurnEnvelope {
        TurnEnvelope(surface: surface, agent: agent, verifiedChatId: verifiedChatId,
            verifiedUserId: verifiedUserId, commandSignatureVerified: commandSignatureVerified,
            deliveryRoute: deliveryRoute, declaredRemote: declaredRemote, macContinuation: continuation, workIdentity: workIdentity,
            answerExperienceID: answerExperienceID)
    }

    public func withDeliveryRoute(_ route: DeliveryRoute?) -> TurnEnvelope {
        TurnEnvelope(surface: surface, agent: agent, verifiedChatId: verifiedChatId,
            verifiedUserId: verifiedUserId, commandSignatureVerified: commandSignatureVerified,
            deliveryRoute: route, declaredRemote: declaredRemote, macContinuation: macContinuation,
            workIdentity: workIdentity, answerExperienceID: answerExperienceID)
    }

    public var replyRoute: DeliveryRoute {
        deliveryRoute ?? DeliveryRoute(surface: surface)
    }

    /// Persist provenance without a trust verdict: each turn's gate must decide authority afresh.
    public func persistedMetadata() -> JSONValue {
        var object: [String: JSONValue] = ["surface": .string(surface)]
        func put(_ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            object[key] = .string(value)
        }
        put("agent", agent.trimmedNonEmpty)
        if let declaredRemote { object["declaredRemote"] = .bool(declaredRemote) }
        put("workIdentity", workIdentity)
        put("answerExperienceID", answerExperienceID)
        put("chatId", verifiedChatId)
        put("userId", verifiedUserId)
        if let door = deliveryRoute?.surface.trimmedNonEmpty, door != surface, door == "caller-result" { object["routeSurface"] = .string(door) }
        put("requesterUserId", deliveryRoute?.requesterUserId.trimmedNonEmpty)
        put("destinationId", deliveryRoute?.destinationId.trimmedNonEmpty)
        put("threadId", deliveryRoute?.threadId.trimmedNonEmpty)
        put("sourceKey", deliveryRoute?.sourceKey.trimmedNonEmpty)
        put("replyTo", deliveryRoute?.replyTo.trimmedNonEmpty)
        put("correlationId", deliveryRoute?.correlationId.trimmedNonEmpty)
        return .object(object)
    }

    /// Restored envelopes label provenance only; they never authorize tool calls.
    public static func fromPersistedMetadata(_ value: JSONValue?) -> TurnEnvelope? {
        guard case .object(let object)? = value else { return nil }
        func read(_ key: String) -> String? {
            guard case .string(let string)? = object[key] else { return nil }
            return string.trimmedNonEmpty
        }
        guard let surface = read("surface") else { return nil }
        let declaredRemote: Bool?
        switch object["declaredRemote"] {
        case .bool(let value)?: declaredRemote = value
        case nil: declaredRemote = nil
        default: return nil
        }
        let route = ChatToolSessionContext.ReplyRoute(
            surface: read("routeSurface") ?? surface,
            destinationId: read("destinationId"),
            threadId: read("threadId"),
            sourceKey: read("sourceKey"),
            replyTo: read("replyTo"),
            correlationId: read("correlationId"),
            requesterUserId: read("requesterUserId") ?? read("userId")
        )
        return TurnEnvelope(
            surface: surface,
            agent: read("agent"),
            verifiedChatId: read("chatId"),
            verifiedUserId: read("userId"),
            deliveryRoute: route,
            declaredRemote: declaredRemote,
            workIdentity: read("workIdentity"),
            answerExperienceID: read("answerExperienceID")
        )
    }

    /// Only the explicit ingress envelope supplies identity. Missing provenance is unbound,
    /// never authenticated or local merely because a caller supplied a surface spelling.
    public static func current(turn: Turn?, surface: String) -> TurnEnvelope {
        if let bound = turn?.envelope {
            return bound
        }
        return TurnEnvelope(
            surface: surface,
            declaredRemote: true
        )
    }
}
