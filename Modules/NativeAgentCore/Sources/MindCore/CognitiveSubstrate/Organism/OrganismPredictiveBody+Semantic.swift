import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `OrganismPredictiveBody+Semantic.swift` | `OrganismPredictiveBody`: scoped expectations, reactions and stable IDs |

public enum OrganismSemanticExpectation {
    public static let mintMetadataKey = "semanticExpectation"
    public static let reactionMetadataKey = "semanticReaction"

    public static let concernField = "concern"
    static let mindEpochField = "mindEpoch"
    public static let reactionField = "reaction"
    public static let sessionField = "session"
    public static let turnField = "turn"
    public static let pushbackReaction = "pushback"
    public static let confirmedReaction = "confirmed"
    public static let maximumPendingPerSession = 3
    public static let horizon: TimeInterval = 24 * 60 * 60
    public static let idPrefix = "semantic"

    public static func scope(in metadata: [String: JSONValue], key: String) -> OrganismSemanticScope? {
        guard case .object(let object)? = metadata[key],
              case .string(let rawSession)? = object[sessionField],
              case .string(let rawTurn)? = object[turnField] else { return nil }
        let scope = OrganismSemanticScope(sessionID: rawSession, turnID: rawTurn)
        return scope.isUsable ? scope : nil
    }

    public static func concern(in metadata: [String: JSONValue], key: String) -> String? {
        field(concernField, in: metadata, key: key)
    }

    static func careID(forConcern concern: String) -> UUID? {
        guard concern.hasPrefix("care:") else { return nil }
        return UUID(uuidString: String(concern.dropFirst(5)))
    }

    static func field(_ field: String, in metadata: [String: JSONValue], key: String) -> String? {
        metadata[key]?.objectValue?[field]?.trimmedString
    }
}

public struct OrganismSemanticScope: Codable, Sendable, Equatable {
    public let sessionID: String
    public let turnID: String

    public init(sessionID: String, turnID: String) {
        self.sessionID = String(
            sessionID.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)
        )
        self.turnID = String(
            turnID.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120)
        )
    }

    public var isUsable: Bool { !sessionID.isEmpty && !turnID.isEmpty }
}

public struct OrganismSemanticCare: Codable, Sendable, Equatable {
    public let id: UUID
    public let mindEpoch: UInt64
}

extension OrganismPredictiveBody {

    static func mintSemanticExpectation(
        signal: SomaticSignal,
        in ledger: inout OrganismPredictionLedger
    ) {
        guard let rawLabel = OrganismSemanticExpectation.field(
            OrganismSemanticExpectation.concernField,
            in: signal.metadata,
            key: OrganismSemanticExpectation.mintMetadataKey
        ) else { return }
        let label = OrganismToken.canonicalToken(rawLabel)
        guard label != "unknown" else { return }
        guard let scope = OrganismSemanticExpectation.scope(
            in: signal.metadata,
            key: OrganismSemanticExpectation.mintMetadataKey
        ) else { return }
        let id = semanticExpectationID(signal: signal, label: label, scope: scope)
        guard ledger.predictions[id] == nil else { return }

        let sessionPending = ledger.predictions.values
            .filter {
                $0.kind == .semanticExpectation && $0.status == .pending
                    && $0.semanticScope?.sessionID == scope.sessionID
            }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt { return lhs.createdAt < rhs.createdAt }
                return lhs.id < rhs.id
            }
        if sessionPending.count >= OrganismSemanticExpectation.maximumPendingPerSession {
            let overflow = sessionPending.count
                - OrganismSemanticExpectation.maximumPendingPerSession + 1
            for stale in sessionPending.prefix(overflow) {
                ledger.predictions.removeValue(forKey: stale.id)
            }
        }

        let i = OrganismBodyConfidence.clamp(signal.intensity)
        let semanticCare: OrganismSemanticCare?
        if let careID = OrganismSemanticExpectation.careID(forConcern: rawLabel),
           case .int(let epoch)? = signal.metadata[OrganismSemanticExpectation.mintMetadataKey]?
               .objectValue?[OrganismSemanticExpectation.mindEpochField] {
            semanticCare = OrganismSemanticCare(id: careID, mindEpoch: UInt64(bitPattern: epoch))
        } else {
            semanticCare = nil
        }
        ledger.predictions[id] = OrganismPrediction(
            id: id,
            kind: .semanticExpectation,
            sourceOrgan: OrganismToken.canonicalToken(signal.sourceOrgan),
            createdAt: signal.occurredAt,
            dueAt: signal.occurredAt.addingTimeInterval(OrganismSemanticExpectation.horizon),
            confidence: 0.5 + 0.3 * i,
            uncertainty: 0.5 - 0.2 * i,
            lastUpdatedAt: signal.occurredAt,
            semanticScope: scope,
            semanticCare: semanticCare
        )
    }

    static func semanticPredictionsResolved(
        by signal: SomaticSignal, in ledger: OrganismPredictionLedger
    ) -> (reaction: String, ids: [String])? {
        guard let reaction = OrganismSemanticExpectation.field(
            OrganismSemanticExpectation.reactionField,
            in: signal.metadata,
            key: OrganismSemanticExpectation.reactionMetadataKey
        ), [OrganismSemanticExpectation.pushbackReaction,
            OrganismSemanticExpectation.confirmedReaction].contains(reaction),
        let scope = OrganismSemanticExpectation.scope(
            in: signal.metadata,
            key: OrganismSemanticExpectation.reactionMetadataKey
        ) else { return nil }
        let ids = ledger.predictions.values.filter {
            $0.kind == .semanticExpectation && $0.status == .pending
                && $0.semanticScope == scope && signal.occurredAt > $0.createdAt
                && signal.occurredAt >= $0.lastUpdatedAt
        }.map(\.id).sorted()
        return (reaction, ids)
    }

    static func resolveSemanticExpectations(
        signal: SomaticSignal,
        ledger: inout OrganismPredictionLedger,
        chemicalState: inout ChemicalState,
        correctionConfidence: Double = 0
    ) {
        guard let resolution = semanticPredictionsResolved(by: signal, in: ledger) else { return }
        let reaction = resolution.reaction
        let violated = reaction == OrganismSemanticExpectation.pushbackReaction
        if violated, resolution.ids.isEmpty, correctionConfidence > 0 {
            chemicalState.confidence = OrganismChemistry.lower(chemicalState.confidence, by: correctionConfidence)
        }
        let intensity = OrganismBodyConfidence.clamp(max(0.2, signal.intensity))
        for id in resolution.ids {
            guard let prediction = ledger.predictions[id] else { continue }
            settlePrediction(
                prediction,
                satisfied: !violated,
                anticipated: true,
                at: signal.occurredAt,
                intensity: intensity,
                ledger: &ledger,
                chemicalState: &chemicalState
            )
        }
    }

    public static func semanticExpectationID(
        signal: SomaticSignal,
        label: String,
        scope: OrganismSemanticScope
    ) -> String {
        let components = unsafe [
            signal.sourceOrgan,
            scope.sessionID,
            scope.turnID,
            label,
            String(format: "%.0f", signal.occurredAt.timeIntervalSince1970.rounded(.towardZero) + 0),
        ]
        let identity = components.map { "\($0.utf8.count):\($0)" }.joined()
        let digest = SHA256Hex.of(Data(identity.utf8))
        return "\(OrganismSemanticExpectation.idPrefix):\(digest)"
    }
}
