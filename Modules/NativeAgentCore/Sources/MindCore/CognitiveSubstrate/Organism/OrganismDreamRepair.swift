import Foundation
import PersistenceCore
import NativeAgentShared
// Blueprint: | `OrganismDreamRepair.swift` | Typed field repair readings, plan validation and durable receipts |

public enum OrganismRepairOperationKind: String, Codable, Sendable, Equatable, CaseIterable {
    case softenHighArousal
    case strengthenWarmAssociation
    case weakenNoisyLoop
    case flagContradiction
}

public struct OrganismRepairOperation: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var kind: OrganismRepairOperationKind
    public var targetID: String
    public var delta: Double

    public init(
        id: String,
        kind: OrganismRepairOperationKind,
        targetID: String,
        delta: Double
    ) {
        self.id = String(id.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        self.kind = kind
        self.targetID = String(targetID.trimmingCharacters(in: .whitespacesAndNewlines).prefix(120))
        self.delta = (delta).clampedSigned()
    }
}

public struct OrganismDreamRepairEvidence: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var label: String
    public var summary: String

    public init(id: String, label: String, summary: String) {
        self.id = Self.clean(id, limit: 120, fallback: "evidence")
        self.label = Self.clean(label, limit: 80, fallback: "Evidence")
        self.summary = Self.clean(summary, limit: 220, fallback: "bounded local repair evidence")
    }

    static func clean(_ value: String, limit: Int, fallback: String) -> String {
        let oneLine = value
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !oneLine.isEmpty else { return fallback }
        let lower = oneLine.lowercased()
        if JSONValueBounding.containsSecretLikeValue(oneLine)
            || lower.contains("authorization:")
            || lower.contains("api_key")
            || lower.contains("secret") {
            return "private evidence hidden"
        }
        return String(oneLine.prefix(limit))
    }
}

public struct OrganismDreamRepairReceipt: Codable, Sendable, Equatable, Identifiable {
    public struct Progress: Codable, Sendable, Equatable {
        public let generation: UInt64
        public let captured: [String]
        public let moved: [String]
        public let remaining: [String]
    }

    public var id: UUID
    public var generatedAt: Date
    public var reason: String
    public var feltDaySummaryCharacters: Int
    public var operations: [OrganismRepairOperation]
    public var evidence: [OrganismDreamRepairEvidence]
    public var flagCount: Int
    public var sourceFieldGeneration: UInt64
    public var progress: Progress?

    public init(
        id: UUID,
        generatedAt: Date,
        reason: String,
        feltDaySummaryCharacters: Int,
        operations: [OrganismRepairOperation],
        evidence: [OrganismDreamRepairEvidence] = [],
        flagCount: Int = 0,
        sourceFieldGeneration: UInt64 = 0
    ) {
        self.id = id
        self.generatedAt = generatedAt
        self.reason = String(reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        self.feltDaySummaryCharacters = max(0, feltDaySummaryCharacters)
        self.operations = Array(operations.prefix(32))
        self.evidence = Array(evidence.prefix(16))
        self.flagCount = max(0, flagCount)
        self.sourceFieldGeneration = sourceFieldGeneration
    }

    enum CodingKeys: String, CodingKey {
        case id
        case generatedAt
        case reason
        case feltDaySummaryCharacters
        case operations
        case evidence
        case flagCount
        case sourceFieldGeneration
        case progress
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try c.decode(UUID.self, forKey: .id),
            generatedAt: try c.decode(Date.self, forKey: .generatedAt),
            reason: try c.decode(String.self, forKey: .reason),
            feltDaySummaryCharacters: try c.decodeIfPresent(Int.self, forKey: .feltDaySummaryCharacters) ?? 0,
            operations: try c.decodeIfPresent([OrganismRepairOperation].self, forKey: .operations) ?? [],
            evidence: try c.decodeIfPresent([OrganismDreamRepairEvidence].self, forKey: .evidence) ?? [],
            flagCount: try c.decodeIfPresent(Int.self, forKey: .flagCount) ?? 0,
            sourceFieldGeneration: try c.decodeIfPresent(UInt64.self, forKey: .sourceFieldGeneration) ?? 0
        )
        progress = try c.decodeIfPresent(Progress.self, forKey: .progress)
    }

    public static let empty = OrganismDreamRepairReceipt(
        id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)),
        generatedAt: Date(timeIntervalSince1970: 0),
        reason: "none",
        feltDaySummaryCharacters: 0,
        operations: []
    )
}

public struct OrganismDreamRepairSummary: Codable, Sendable, Equatable {
    public var receiptCount: Int
    public var lastRepairAt: Date?
    public var lastReason: String?
    public var lastOperationCount: Int
    public var softenedNodes: Int
    public var strengthenedEdges: Int
    public var weakenedEdges: Int
    public var flaggedContradictions: Int
    public var feltDaySummaryCharacters: Int
    public var latestEvidence: [OrganismDreamRepairEvidence]

    public init(
        receiptCount: Int = 0,
        lastRepairAt: Date? = nil,
        lastReason: String? = nil,
        lastOperationCount: Int = 0,
        softenedNodes: Int = 0,
        strengthenedEdges: Int = 0,
        weakenedEdges: Int = 0,
        flaggedContradictions: Int = 0,
        feltDaySummaryCharacters: Int = 0,
        latestEvidence: [OrganismDreamRepairEvidence] = []
    ) {
        self.receiptCount = max(0, receiptCount)
        self.lastRepairAt = lastRepairAt
        self.lastReason = lastReason
        self.lastOperationCount = max(0, lastOperationCount)
        self.softenedNodes = max(0, softenedNodes)
        self.strengthenedEdges = max(0, strengthenedEdges)
        self.weakenedEdges = max(0, weakenedEdges)
        self.flaggedContradictions = max(0, flaggedContradictions)
        self.feltDaySummaryCharacters = max(0, feltDaySummaryCharacters)
        self.latestEvidence = Array(latestEvidence.prefix(12))
    }

    public static let empty = OrganismDreamRepairSummary()
}

public struct OrganismDreamRepairState: Codable, Sendable, Equatable {
    public var receiptCount: Int
    public var lastReceipt: OrganismDreamRepairReceipt?

    public init(
        receiptCount: Int = 0,
        lastReceipt: OrganismDreamRepairReceipt? = nil
    ) {
        self.receiptCount = max(0, receiptCount)
        self.lastReceipt = lastReceipt
    }

    private enum CodingKeys: String, CodingKey {
        case receiptCount, lastReceipt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            receiptCount: try container.decodeIfPresent(Int.self, forKey: .receiptCount) ?? 0,
            lastReceipt: try container.decodeIfPresent(OrganismDreamRepairReceipt.self, forKey: .lastReceipt)
        )
    }

    public static let empty = OrganismDreamRepairState()

    public func summary() -> OrganismDreamRepairSummary {
        guard let receipt = lastReceipt else { return .empty }
        return OrganismDreamRepairSummary(
            receiptCount: receiptCount,
            lastRepairAt: receipt.generatedAt,
            lastReason: receipt.reason,
            lastOperationCount: receipt.operations.count,
            softenedNodes: receipt.operations.filter { $0.kind == .softenHighArousal }.count,
            strengthenedEdges: receipt.operations.filter { $0.kind == .strengthenWarmAssociation }.count,
            weakenedEdges: receipt.operations.filter { $0.kind == .weakenNoisyLoop }.count,
            flaggedContradictions: receipt.flagCount,
            feltDaySummaryCharacters: receipt.feltDaySummaryCharacters,
            latestEvidence: receipt.evidence
        )
    }
}

public enum OrganismDreamRepair {
    private static let maximumOperations = 16
    private static let maximumFeltSummaryCharacters = 1_200

    static func hasRepairableCharge(_ node: OrganismNode) -> Bool {
        node.charge >= 0.12
    }

    static func hasRepairableNoise(_ edge: OrganismEdge) -> Bool {
        edge.uncertainty >= 0.18 || (edge.eligibility >= 0.45 && edge.weight >= 0.12)
    }

    struct Applied {
        let captured: [String]
        var operations: [OrganismRepairOperation] = []
        var moved: Set<String> = []
    }

    package struct Plan: Sendable {
        fileprivate let captured: [String]
        fileprivate var edits: [FieldEdit] = []

        func apply(to field: inout OrganismField, within opportunity: OrganismResidualRepairOpportunity? = nil) -> Applied {
            var applied = Applied(captured: captured)
            for edit in edits {
                guard let result = edit.apply(to: &field, within: opportunity), let id = result.moved else { continue }
                applied.operations.append(result.operation)
                applied.moved.insert(id)
            }
            return applied
        }
    }

    fileprivate enum FieldEdit: Sendable {
        case soften(String, charge: Double, activation: Double)
        case edge(String, weight: Double, uncertainty: Double?, eligibility: Double)

        func apply(to field: inout OrganismField, within opportunity: OrganismResidualRepairOpportunity? = nil)
            -> (operation: OrganismRepairOperation, moved: String?)? {
            switch self {
            case let .soften(id, charge, activation):
                guard opportunity?.chargedNodeIDs.contains(id) != false, var node = field.nodes[id], hasRepairableCharge(node),
                      charge < node.charge, activation >= 0.05, activation <= max(0.05, node.activation) else { return nil }
                let delta = charge - node.charge
                node.charge = charge
                node.activation = activation
                field.nodes[id] = node
                return (.init(id: "soften:\(id)", kind: .softenHighArousal, targetID: id, delta: delta), id)
            case let .edge(id, weight, uncertainty, eligibility):
                guard opportunity?.noisyEdgeIDs.contains(id) != false, var edge = field.edges[id],
                      eligibility <= edge.eligibility.clamped01() else { return nil }
                let original = edge
                let kind: OrganismRepairOperationKind
                let verb: String
                if let uncertainty {
                    guard hasRepairableNoise(edge), weight >= 0.01, weight <= max(0.01, edge.weight),
                          uncertainty <= edge.uncertainty.clamped01() else { return nil }
                    kind = .weakenNoisyLoop
                    verb = "weaken"
                    edge.uncertainty = uncertainty
                } else {
                    guard weight >= edge.weight.clamped01() else { return nil }
                    kind = .strengthenWarmAssociation
                    verb = "warm"
                }
                edge.weight = weight
                edge.eligibility = eligibility
                if edge != original { field.edges[id] = edge }
                return (.init(id: "\(verb):\(id)", kind: kind, targetID: id, delta: weight - original.weight), edge != original ? id : nil)
            }
        }
    }

    package struct Reading: Sendable {
        private let field: OrganismField
        private let nodes: [OrganismNode]
        private let edges: [OrganismEdge]
        private let residual: Bool

        init(field: OrganismField, opportunity: OrganismResidualRepairOpportunity? = nil) {
            self.field = field
            residual = opportunity != nil
            nodes = (opportunity.map { $0.chargedNodeIDs.compactMap { field.nodes[$0] } } ?? Array(field.nodes.values))
                .sorted { $0.id < $1.id }
            edges = (opportunity.map { $0.noisyEdgeIDs.compactMap { field.edges[$0] } } ?? Array(field.edges.values))
                .sorted { $0.id < $1.id }
        }

        package var input: JSONValue {
            .object([
                "residual": .bool(residual),
                "nodes": .array(nodes.map { .array([.double($0.charge), .double($0.activation)]) }),
                "edges": .array(edges.map { .array([.double($0.weight), .double($0.uncertainty), .double($0.eligibility)]) }),
            ])
        }

        private struct Edit: Decodable {
            var kind: OrganismRepairOperationKind
            var target: Int
            var values: [Double]
        }

        package func verify(_ answer: JSONValue) throws -> Plan {
            let edits = try JSONDecoder().decode([Edit].self, from: answer.serializedData(pretty: false))
            guard edits.count <= maximumOperations else { throw invalidPlan }
            var working = field
            var plan = Plan(captured: nodes.map(\.id) + edges.map(\.id))
            var seen: [OrganismRepairOperationKind: Set<Int>] = [:]
            for edit in edits {
                guard seen[edit.kind, default: []].insert(edit.target).inserted,
                      edit.values.enumerated().allSatisfy({ index, value in
                          (0...1).contains(value) || (edit.kind == .strengthenWarmAssociation && index == 1 && value.isFinite)
                      }) else { throw invalidPlan }
                let bound: FieldEdit
                switch edit.kind {
                case .softenHighArousal:
                    guard nodes.indices.contains(edit.target), edit.values.count == 2 else { throw invalidPlan }
                    bound = .soften(nodes[edit.target].id, charge: edit.values[0], activation: edit.values[1])
                case .strengthenWarmAssociation, .weakenNoisyLoop:
                    guard edges.indices.contains(edit.target), edit.values.count == 3 else { throw invalidPlan }
                    let id = edges[edit.target].id
                    let warm = edit.kind == .strengthenWarmAssociation
                    if warm {
                        guard !residual, edit.values[1] == working.edges[id]?.uncertainty else { throw invalidPlan }
                    }
                    bound = .edge(id, weight: edit.values[0], uncertainty: warm ? nil : edit.values[1], eligibility: edit.values[2])
                case .flagContradiction:
                    throw invalidPlan
                }
                guard bound.apply(to: &working) != nil else { throw invalidPlan }
                plan.edits.append(bound)
            }
            return plan
        }

        private var invalidPlan: PartCallError {
            .init(code: "bad_field_repair", message: "The field repair returned an invalid operation for its captured evidence.")
        }
    }

    @discardableResult
    static func record(
        _ applied: Applied,
        into body: inout OrganismPersistentState,
        at date: Date,
        signal: SomaticSignal? = nil,
        residualEvidenceCount: Int = 0,
        makeUUID: () -> UUID
    ) -> OrganismDreamRepairReceipt {
        let state = body.dreamRepairState
        let field = body.field
        let operations = applied.operations
        let feltSummary = signal.map { feltDaySummary(from: $0.metadata, limit: maximumFeltSummaryCharacters) } ?? ""
        let evidence = if signal != nil {
            evidenceLinks(feltSummary: feltSummary, operations: operations)
        } else {
            [OrganismDreamRepairEvidence(
                id: "evidence:residual-pressure",
                label: "Prediction and field residuals",
                summary: "Local residual repair used \(residualEvidenceCount) bounded evidence signal(s)."
            )]
        }
        let generation = field.mutationGeneration
        let remaining = field.nodes.values.filter(hasRepairableCharge).map(\.id).sorted()
            + field.edges.values.filter(hasRepairableNoise).map(\.id).sorted()
        var receipt = OrganismDreamRepairReceipt(
            id: makeUUID(), generatedAt: date, reason: signal?.kind.rawValue ?? "residual_pressure",
            feltDaySummaryCharacters: feltSummary.count, operations: operations, evidence: evidence, flagCount: 0,
            sourceFieldGeneration: remaining.isEmpty ? generation : min(state.lastReceipt?.sourceFieldGeneration ?? 0, generation)
        )
        receipt.progress = .init(generation: generation, captured: applied.captured,
            moved: applied.moved.sorted(), remaining: remaining)
        body.field.lastUpdatedAt = date
        body.dreamRepairState = .init(receiptCount: min(state.receiptCount, Int.max - 1) + 1, lastReceipt: receipt)
        return receipt
    }

    private static func evidenceLinks(
        feltSummary: String,
        operations: [OrganismRepairOperation]
    ) -> [OrganismDreamRepairEvidence] {
        var evidence: [OrganismDreamRepairEvidence] = []
        if !feltSummary.isEmpty {
            evidence.append(OrganismDreamRepairEvidence(
                id: "evidence:felt-summary",
                label: "Felt-day summary",
                summary: "Bounded felt summary excerpt: \(feltSummary)"
            ))
        }
        let softened = operations.filter { $0.kind == .softenHighArousal }.count
        let strengthened = operations.filter { $0.kind == .strengthenWarmAssociation }.count
        let weakened = operations.filter { $0.kind == .weakenNoisyLoop }.count
        if softened + strengthened + weakened > 0 {
            evidence.append(OrganismDreamRepairEvidence(
                id: "evidence:field-repair",
                label: "Field repair",
                summary: "Field repair softened \(softened), strengthened \(strengthened), weakened \(weakened)."
            ))
        }
        return Array(evidence.prefix(12))
    }

    private static func feltDaySummary(from metadata: [String: JSONValue], limit: Int) -> String {
        guard case .string(let raw)? = metadata["feltDaySummary"] else { return "" }
        return String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
    }
}
