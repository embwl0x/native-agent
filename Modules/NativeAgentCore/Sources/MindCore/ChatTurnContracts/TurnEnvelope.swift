import NativeAgentShared
import NativeAgentCore
import DeskCore
import PersistenceCore
// Blueprint: | `TurnEnvelope.swift` | Turn provenance, transport-bound delivery and persisted attribution |

public struct TurnEnvelope: Sendable, Equatable {
    public typealias DeliveryRoute = ChatToolSessionContext.ReplyRoute

    public private(set) var surface: String
    public private(set) var agent: String?
    public private(set) var verifiedChatId: String?
    public private(set) var verifiedUserId: String?
    public private(set) var commandSignatureVerified: Bool?
    public private(set) var deliveryRoute: DeliveryRoute?
    public private(set) var declaredRemote: Bool?
    public let workIdentity: String?
    public var answerExperienceID: String?
    public private(set) var senderIsNotOwner: Bool?
    package private(set) var approvedReplay: SecurityOriginContext.Replay?

    public init(
        surface: String,
        agent: String? = nil,
        verifiedChatId: String? = nil,
        verifiedUserId: String? = nil,
        commandSignatureVerified: Bool? = nil,
        deliveryRoute: DeliveryRoute? = nil,
        declaredRemote: Bool? = nil,
        workIdentity: String? = nil,
        answerExperienceID: String? = nil,
        senderIsNotOwner: Bool? = nil
    ) {
        self.surface = surface
        self.agent = agent
        self.verifiedChatId = verifiedChatId.trimmedNonEmpty
        self.verifiedUserId = verifiedUserId.trimmedNonEmpty
        self.commandSignatureVerified = commandSignatureVerified
        self.deliveryRoute = deliveryRoute
        self.declaredRemote = declaredRemote
        self.workIdentity = workIdentity
        self.answerExperienceID = answerExperienceID
        self.senderIsNotOwner = senderIsNotOwner
    }

    public static func native(_ workIdentity: String, surface: String = "chat") -> TurnEnvelope {
        TurnEnvelope(surface: surface, agent: "self", declaredRemote: false, workIdentity: workIdentity)
    }

    public static func personOnMac(_ workIdentity: String, surface: String = "chat") -> TurnEnvelope {
        TurnEnvelope(surface: surface, declaredRemote: false, workIdentity: workIdentity)
    }

    public func withDeliveryRoute(_ route: DeliveryRoute?) -> TurnEnvelope {
        replacing(deliveryRoute: .some(route))
    }

    package func replacing(
        surface: String? = nil,
        agent: String?? = nil,
        verifiedChatId: String?? = nil,
        verifiedUserId: String?? = nil,
        commandSignatureVerified: Bool?? = nil,
        deliveryRoute: DeliveryRoute?? = nil,
        declaredRemote: Bool?? = nil
    ) -> TurnEnvelope {
        var copy = self
        if let surface { copy.surface = surface }
        if let agent { copy.agent = agent }
        if let verifiedChatId { copy.verifiedChatId = verifiedChatId.trimmedNonEmpty }
        if let verifiedUserId { copy.verifiedUserId = verifiedUserId.trimmedNonEmpty }
        if let commandSignatureVerified { copy.commandSignatureVerified = commandSignatureVerified }
        if let deliveryRoute { copy.deliveryRoute = deliveryRoute }
        if let declaredRemote { copy.declaredRemote = declaredRemote }
        return copy
    }

    package func replaying(_ replay: SecurityOriginContext.Replay) -> TurnEnvelope {
        var copy = replacing(commandSignatureVerified: .some(true))
        copy.approvedReplay = replay
        return copy
    }

    private var recordedSenderSigned: Bool?
    private var senderSigned: Bool? {
        if let approvedReplay { return approvedReplay.senderSigned }
        return recordedSenderSigned ?? commandSignatureVerified
    }

    public var otherSender: String? {
        guard senderIsNotOwner == true else { return nil }
        return [surface, verifiedUserId].compactMap { $0 }.joined(separator: ":")
    }

    public var replyRoute: DeliveryRoute {
        deliveryRoute ?? DeliveryRoute(surface: surface)
    }

    public func persistedMetadata() -> JSONValue {
        .object(persistedFields(approvalOrigin: false))
    }

    package func persistedApprovalOrigin(sessionID: String?) -> JSONValue {
        var fields = persistedFields(approvalOrigin: true)
        fields["sessionId"] = sessionID.trimmedNonEmpty.map(JSONValue.string)
        return .object(fields)
    }

    private func persistedFields(approvalOrigin: Bool) -> [String: JSONValue] {
        let recordedSurface: JSONValue = approvalOrigin ? (replyRoute.surface.trimmedNonEmpty.map(JSONValue.string) ?? .null) : .string(surface)
        var object = ["surface": recordedSurface]
        func put(_ key: String, _ value: String?) {
            guard let value, !value.isEmpty else { return }
            object[key] = .string(value)
        }
        put("agent", agent.trimmedNonEmpty)
        object["senderSigned"] = senderSigned.map(JSONValue.bool)
        if let declaredRemote { object["declaredRemote"] = .bool(declaredRemote) }
        put("workIdentity", workIdentity)
        put("answerExperienceID", approvalOrigin ? answerExperienceID.trimmedNonEmpty : answerExperienceID)
        put("chatId", verifiedChatId)
        put("userId", verifiedUserId)
        if let senderIsNotOwner { object["senderIsNotOwner"] = .bool(senderIsNotOwner) }
        if !approvalOrigin, let door = deliveryRoute?.surface.trimmedNonEmpty, door != surface {
            object["routeSurface"] = .string(door)
        }
        put("requesterUserId", deliveryRoute?.requesterUserId.trimmedNonEmpty)
        put("destinationId", deliveryRoute?.destinationId.trimmedNonEmpty)
        put("threadId", deliveryRoute?.threadId.trimmedNonEmpty)
        put("sourceKey", deliveryRoute?.sourceKey.trimmedNonEmpty)
        put("replyTo", deliveryRoute?.replyTo.trimmedNonEmpty)
        put("correlationId", deliveryRoute?.correlationId.trimmedNonEmpty)
        return object
    }

    public static func fromPersistedMetadata(_ value: JSONValue?) -> TurnEnvelope? {
        guard case .object(let object)? = value else { return nil }
        return decodePersistedFields(object)
    }

    package static func fromPersistedApprovalOrigin(_ object: [String: JSONValue], surface: String) -> TurnEnvelope? {
        decodePersistedFields(object, approvalSurface: surface)
    }

    private static func decodePersistedFields(_ object: [String: JSONValue], approvalSurface: String? = nil) -> TurnEnvelope? {
        func read(_ key: String) -> String? {
            guard case .string(let string)? = object[key] else { return nil }
            return string.trimmedNonEmpty
        }
        guard let surface = approvalSurface ?? read("surface") else { return nil }
        let declaredRemote: Bool?
        switch object["declaredRemote"] {
        case .bool(let value)?: declaredRemote = value
        case nil: declaredRemote = nil
        case .null? where approvalSurface != nil: declaredRemote = nil
        default: return nil
        }
        let senderIsNotOwner: Bool?
        switch object["senderIsNotOwner"] {
        case .bool(let value)?: senderIsNotOwner = value
        case nil: senderIsNotOwner = nil
        default: return nil
        }
        let route = ChatToolSessionContext.ReplyRoute(
            surface: read(approvalSurface == nil ? "routeSurface" : "surface") ?? surface,
            destinationId: read("destinationId"),
            threadId: read("threadId"),
            sourceKey: read("sourceKey"),
            replyTo: read("replyTo"),
            correlationId: read("correlationId"),
            requesterUserId: read("requesterUserId") ?? (approvalSurface == nil ? read("userId") : nil)
        )
        var envelope = TurnEnvelope(
            surface: surface,
            agent: read("agent"),
            verifiedChatId: read("chatId"),
            verifiedUserId: read("userId"),
            deliveryRoute: approvalSurface == nil || route.stringFields.count > 1 ? route : nil,
            declaredRemote: declaredRemote,
            workIdentity: read("workIdentity"),
            answerExperienceID: read("answerExperienceID"),
            senderIsNotOwner: senderIsNotOwner
        )
        if case .bool(let signed)? = object["senderSigned"] { envelope.recordedSenderSigned = signed }
        return envelope
    }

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
