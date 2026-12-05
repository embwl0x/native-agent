import CryptoKit
import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ResponseOutcomeObservationV2.swift` | Versioned outcome evidence and tool and motor references |

/// An absent receipt remains absent; it cannot become failure or zero use.
public enum OutcomeEvidenceState: String, Codable, Sendable, Equatable, CaseIterable {
    case observed
    case verified
    case unverified
    case unknown
    case censored
    case notApplicable = "not_applicable"
}

public struct ResponseOutcomeToolReference: Codable, Sendable, Equatable {
    public let callID: String
    public let tool: String
    public let resultClass: String

    public init(callID: String, tool: String, resultClass: String) {
        self.callID = callID
        self.tool = tool
        self.resultClass = resultClass
    }
}

public struct ResponseOutcomeMotorReference: Codable, Sendable, Equatable {
    /// Share the opaque SHA-256 identity across domain read models so late settlement needs no persisted action payload.
    public let actionID: String
    /// The bounded owner locator selects a read model; it grants no authority and supplies no action arguments.
    /// A missing locator remains unresolvable.
    public let ownerActionID: String?
    public let domain: String
    public let verification: OutcomeEvidenceState

    public init(
        actionID: String,
        ownerActionID: String? = nil,
        domain: String,
        verification: OutcomeEvidenceState
    ) {
        self.actionID = actionID
        self.ownerActionID = ownerActionID
        self.domain = domain
        self.verification = verification
    }
}

/// Retain only payload-free facts known before the transcript lock; later reactions and settlement stay append-only.
public struct ResponseOutcomeObservationV2: Codable, Sendable, Equatable {
    public static let schema = "response.outcome-observation.v2"
    public static let requiredDimensionKeys: Set<String> = [
        "responsePersistence", "context", "provider", "tools", "motor", "reaction",
    ]

    public let schema: String
    public let turnID: String
    public let messageID: String
    public let sessionID: String
    public let surface: String
    public let observedAt: String
    public let responsePersistence: String
    public let contextGenerationID: Int64?
    public let contextSelectionReceiptID: String?
    /// Use the admitted route, never a model-name inference; absent context leaves provider evidence unknown.
    public let providerID: String?
    public let providerModel: String?
    public let reasoningEffort: String?
    public let turnElapsedMs: Int?
    public let tools: [ResponseOutcomeToolReference]
    public let motorActions: [ResponseOutcomeMotorReference]
    public private(set) var dimensionStates: [String: OutcomeEvidenceState]

    public init(
        turnID: String,
        messageID: String,
        sessionID: String,
        surface: String,
        observedAt: String,
        responsePersistence: String,
        contextGenerationID: Int64?,
        contextSelectionReceiptID: String?,
        providerID: String? = nil,
        providerModel: String?,
        reasoningEffort: String?,
        turnElapsedMs: Int?,
        tools: [ResponseOutcomeToolReference],
        motorActions: [ResponseOutcomeMotorReference],
        dimensionStates: [String: OutcomeEvidenceState]
    ) {
        self.schema = Self.schema
        self.turnID = turnID
        self.messageID = messageID
        self.sessionID = sessionID
        self.surface = surface
        self.observedAt = observedAt
        self.responsePersistence = responsePersistence
        self.contextGenerationID = contextGenerationID
        self.contextSelectionReceiptID = contextSelectionReceiptID
        self.providerID = providerID
        self.providerModel = providerModel
        self.reasoningEffort = reasoningEffort
        self.turnElapsedMs = turnElapsedMs
        self.tools = tools
        self.motorActions = motorActions
        self.dimensionStates = dimensionStates
    }

    public var jsonValue: JSONValue {
        (try? JSONValue.fromEncodable(self)) ?? .null
    }

    public init?(jsonValue: JSONValue) {
        guard let data = try? jsonValue.serializedData(pretty: false),
              let decoded = try? JSONDecoder().decode(Self.self, from: data),
              decoded.schema == Self.schema,
              Self.closedToken(decoded.turnID, maximum: 128) != nil,
              Self.closedToken(decoded.messageID, maximum: 128) != nil,
              NativeAgentChatSessionID.normalizedPathComponent(decoded.sessionID)
                == decoded.sessionID,
              Self.closedToken(decoded.surface, maximum: 128) != nil,
              NativeTimestampFormat.parseISO8601FractionalFirst(decoded.observedAt) != nil,
              ["persisted", "partial", "cancelled", "failed"].contains(decoded.responsePersistence),
              decoded.tools.count <= 64,
              decoded.motorActions.count <= 64,
              decoded.turnElapsedMs.map({ (0...(24 * 60 * 60 * 1_000)).contains($0) }) ?? true,
              decoded.contextGenerationID.map({ $0 >= 0 }) ?? true,
              decoded.providerID.map({ Self.closedToken($0, maximum: 128) != nil }) ?? true,
              decoded.providerModel.map({ Self.closedToken($0, maximum: 256) != nil }) ?? true,
              Set(decoded.dimensionStates.keys) == Self.requiredDimensionKeys,
              decoded.dimensionStates.keys.allSatisfy({ Self.closedToken($0, maximum: 64) != nil }),
              decoded.tools.allSatisfy(Self.validTool),
              decoded.motorActions.allSatisfy(Self.validMotor)
        else { return nil }
        self = decoded
    }

    func promotingReactionEvidence() -> Self {
        var copy = self
        copy.dimensionStates["reaction"] = .observed
        return copy
    }

    package static func aggregateMotorEvidence(
        _ states: [OutcomeEvidenceState]
    ) -> OutcomeEvidenceState {
        guard !states.isEmpty else { return .notApplicable }
        if states.allSatisfy({ $0 == .verified }) { return .verified }
        if states.contains(.unknown) { return .unknown }
        if states.contains(.unverified) { return .unverified }
        if states.contains(.censored) { return .censored }
        return .observed
    }

    /// Retain only owner-minted UUID or SHA-256 locators so paths, payloads and model-supplied labels cannot enter outcome anchors.
    package static func safeOwnerActionID(_ raw: String) -> String? {
        if UUID(uuidString: raw) != nil { return raw }
        return isOpaqueSHA256(raw) ? raw : nil
    }

    private static func validTool(_ value: ResponseOutcomeToolReference) -> Bool {
        closedToken(value.callID, maximum: 128) != nil
            && closedToken(value.tool, maximum: 128) != nil
            && ["succeeded", "failed", "refused", "cancelled", "timeout", "unknown"].contains(value.resultClass)
    }

    private static func validMotor(_ value: ResponseOutcomeMotorReference) -> Bool {
        isOpaqueSHA256(value.actionID)
            && (value.ownerActionID.map { safeOwnerActionID($0) == $0 } ?? true)
            && closedToken(value.domain, maximum: 128) != nil
    }

    private static func isOpaqueSHA256(_ raw: String) -> Bool {
        raw.count == 64 && raw.unicodeScalars.allSatisfy(
            CharacterSet(charactersIn: "0123456789abcdef").contains
        )
    }

    package static func closedToken(_ raw: String?, maximum: Int) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._:/"))
        guard raw == trimmed, !trimmed.isEmpty, trimmed.count <= maximum,
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return trimmed
    }
}
