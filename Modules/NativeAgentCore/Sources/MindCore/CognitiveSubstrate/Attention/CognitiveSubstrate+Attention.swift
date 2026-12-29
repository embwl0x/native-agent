import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `CognitiveSubstrate+Attention.swift` | Checked care identity, atomic worth landing, drive claims and returns |

public enum CareTouchReading: Sendable, Equatable {
    public struct Crossing: Sendable, Equatable {
        public let care: CognitiveCare
        public let standout: Double
        public let bar: Double
    }
    public struct Answer: Sendable, Equatable {
        public let care: CognitiveCare
        public let question: String
        public let standout: Double
        public let bar: Double
    }
    case touches(care: CognitiveCare, standout: Double?, bar: Double, charge: Double, crossed: Crossing?, answers: Answer?)
    case unavailable(String)
    case off
    case none
}

public struct AttentionNode: Sendable, Equatable {
    public let key: String
    public let about: String
    public let care: UUID?
}

public struct AttentionClaim: Sendable {
    public let id: UUID
    public let node: AttentionNode
    public let drive: Double
    public let epoch: UInt64
}

public enum AttentionInputError: Error, LocalizedError, Sendable, Equatable {
    case missingCare(UUID)
    case invalidWorth
    case invalidDrive
    case invalidHalfLife

    public var errorDescription: String? {
        switch self {
        case .missingCare(let id): "the selected attention care \(id.uuidString) is missing; repair the care reference"
        case .invalidWorth: "attention worth must be finite and nonnegative; repair the weighing result"
        case .invalidDrive: "attention drive must be finite and nonnegative; repair its source"
        case .invalidHalfLife: "attention half-life must be finite and positive; repair the care depth or field configuration"
        }
    }
}

public struct AttentionLanding: Sendable {
    public struct Row: Sendable {
        public let subject: String
        public let fields: [String: JSONValue]
    }
    public let id: UUID
    public let at: Date
    public let rows: [Row]

    var payload: JSONValue {
        .object(["id": .string(id.uuidString), "at": .double(at.timeIntervalSince1970),
                 "rows": .array(rows.map { .object(["subject": .string($0.subject), "fields": .object($0.fields)]) })])
    }

    init(id: UUID, at: Date, rows: [Row]) { self.id = id; self.at = at; self.rows = rows }
    init?(payload: JSONValue) {
        guard let fields = payload.objectValue, let rawID = fields["id"]?.stringValue, let id = UUID(uuidString: rawID),
              let at = fields["at"]?.numberValue(coercingStrings: false, finiteOnly: true),
              let values = fields["rows"]?.arrayValue, !values.isEmpty else { return nil }
        var rows: [Row] = []
        for value in values {
            guard let row = value.objectValue, let subject = row["subject"]?.stringValue, !subject.isEmpty,
                  let contents = row["fields"]?.objectValue,
                  let worth = contents["worth"]?.numberValue(coercingStrings: false, finiteOnly: true), worth >= 0,
                  let drive = contents["drive"]?.numberValue(coercingStrings: false, finiteOnly: true), drive >= 0,
                  contents["node"]?.stringValue != nil, contents["mode"]?.stringValue != nil else { return nil }
            rows.append(Row(subject: subject, fields: contents))
        }
        self.init(id: id, at: Date(timeIntervalSince1970: at), rows: rows)
    }
}

extension CognitiveSubstrate {
    public func hasRestoredAttention() -> Bool {
        persistenceRestored && !persistenceHealth.writesBlocked && !forgettingInFlight
    }

    public func attentionNode(care: UUID?, subject: String, words: String) throws -> AttentionNode {
        let landing = try attentionLanding(care: care, subject: subject, words: words)
        return AttentionNode(key: field.key(of: landing), about: landing.summary, care: care)
    }

    public func attentionNodeKeys(survivingAs id: UUID) throws -> Set<String> {
        try Set(careIDs(survivingAs: id).map { field.key(of: try attentionLanding(care: $0, subject: "", words: "")) })
    }

    public func careIDs(survivingAs id: UUID) -> Set<UUID> {
        let survivor = CognitiveCare.survivorID(for: id, among: cares)
        return Set(cares.keys.filter { $0 == id || (survivor != nil && CognitiveCare.survivorID(for: $0, among: cares) == survivor) })
    }

    private func attentionLanding(care: UUID?, subject: String, words: String) throws -> ContinuityField.Landing {
        if let id = care {
            guard let care = cares[id] else { throw AttentionInputError.missingCare(id) }
            return .init(kind: .care, subject: .init(type: "care", id: care.id.uuidString, label: care.about),
                         halfLife: care.depth.halfLife, summary: care.about)
        }
        return .init(kind: .happening, subject: .init(type: "happening", id: subject), halfLife: configuration.defaultDecayHalfLife, summary: words)
    }

    public func land(
        _ weights: [(worth: Double, care: UUID?, subject: String, words: String, happening: String, row: [String: JSONValue])],
        epoch: UInt64
    ) async throws -> (at: Date, landed: [(node: AttentionNode, drive: Double)], direct: [AttentionLanding.Row]?)? {
        await waitForMaintenanceTransition()
        try requireMindEpoch(epoch)
        let at = dependencies.now()
        guard attentionLanding == nil else { throw CognitivePersistenceError.storeUnavailable }
        guard configuration.enabled, configuration.backgroundMicrocyclesEnabled else { return nil }
        guard !forgettingInFlight, !persistenceHealth.writesBlocked else { throw CognitivePersistenceError.storeUnavailable }
        var nextField = field
        let landed = try weights.map { weight -> (node: AttentionNode, drive: Double) in
            let landing = try attentionLanding(care: weight.care, subject: weight.subject, words: weight.words)
            let landed = try nextField.land(weight.worth, on: landing, now: at, makeUUID: dependencies.makeUUID,
                                            configuration: configuration)
            return (AttentionNode(key: landed.key, about: landing.summary,
                                  care: weight.care), landed.drive)
        }
        let rows = zip(weights, landed).map { weight, landed in
            var row = weight.row
            row["node"] = .string(landed.node.key)
            row["drive"] = .double(landed.drive)
            return AttentionLanding.Row(subject: weight.happening, fields: row)
        }
        if weights.allSatisfy({ $0.worth == 0 }), landed.allSatisfy({ $0.drive < 1 }) {
            return (at, landed, rows)
        }
        field = nextField
        attentionLanding = AttentionLanding(id: dependencies.makeUUID(), at: at, rows: rows)
        markDirty(at: at)
        return (at, landed, nil)
    }

    public func checkpointAttentionLanding() async throws -> AttentionLanding? {
        await waitForMaintenanceTransition()
        guard let landing = attentionLanding else { return nil }
        guard configuration.enabled, configuration.persistenceEnabled else { throw CognitivePersistenceError.storeUnavailable }
        let epoch = mindEpoch
        try await persistAffectAndNodes()
        try requireMindEpoch(epoch)
        return landing
    }

    public func settleAttentionLanding(_ id: UUID) {
        guard attentionLanding?.id == id else { return }
        attentionLanding = nil
        markDirty(at: dependencies.now())
    }

    func attentionCheckpoint() -> CognitiveArtifactWrite {
        .init(kind: "attention_landing", id: stableArtifactID("attention_landing"), status: "current", score: 0,
              payload: .object(["pending": attentionLanding?.payload ?? .null]))
    }

    public func attend(_ node: AttentionNode, drive: Double, at: Date, epoch: UInt64) async throws -> AttentionClaim? {
        await waitForMaintenanceTransition()
        try requireMindEpoch(epoch)
        let claim = AttentionClaim(id: dependencies.makeUUID(), node: node, drive: drive, epoch: epoch)
        guard field.drain(claim) else { return nil }
        markDirty(at: at)
        return claim
    }

    public func spend(_ claim: AttentionClaim) async {
        await waitForMaintenanceTransition()
        if claim.epoch == mindEpoch { _ = field.release(claim) }
    }

    public func restoreDrive(_ claim: AttentionClaim, _ drive: Double) async throws -> Bool {
        await waitForMaintenanceTransition()
        try requireMindEpoch(claim.epoch)
        guard field.release(claim) else { return false }
        let now = dependencies.now()
        guard try field.restore(drive, to: claim.node.key, now: now) else { return false }
        if drive > 0 { markDirty(at: now) }
        return true
    }

    public func igniting() -> (at: Date, epoch: UInt64, nodes: [(node: AttentionNode, drive: Double)]) {
        let at = dependencies.now()
        guard configuration.enabled, configuration.backgroundMicrocyclesEnabled else { return (at, mindEpoch, []) }
        let nodes: [(node: AttentionNode, drive: Double)] = field.igniting(at: at).map { key, node in
            let care = node.kind == .care ? UUID(uuidString: node.subjectReference.id).flatMap { cares[$0] == nil ? nil : $0 } : nil
            return (AttentionNode(key: key, about: node.summary, care: care), node.drive)
        }
        return (at, mindEpoch, nodes)
    }

    public func attentionAffect() -> (arousal: Double, taskPressure: Double, warmth: Double)? {
        guard configuration.enabled else { return nil }
        let affect = projectedAffect(at: dependencies.now())
        return (affect.arousal, affect.taskPressure, affect.socialWarmth)
    }

    public func liveCare(_ id: UUID) -> CognitiveCare? {
        cares[id].flatMap { $0.fadedAt == nil ? $0 : nil }
    }
}
