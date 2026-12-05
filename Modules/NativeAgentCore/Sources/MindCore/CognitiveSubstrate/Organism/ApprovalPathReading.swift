import Foundation
// Blueprint: | `ApprovalPathReading.swift` | Approval path evidence and category |

public enum ApprovalPathCategory: String, Codable, Sendable, Equatable {
    case open
    case closed
    case unknown
}

public struct ApprovalPathReading: Codable, Sendable, Equatable {
    public let category: ApprovalPathCategory
    public let metrics: BodyBeliefMetrics
    public let writable: Bool

    public var compatibilityOpen: Bool? { category == .unknown ? nil : category == .open }

    public init(generatedAt: Date, writable: Bool?, evidence: [BodyEvidenceReference]) {
        self.writable = writable == true
        self.metrics = BodyBeliefMetrics(
            generatedAt: generatedAt,
            estimate: writable == true ? 1 : 0,
            uncertainty: writable == nil ? 1 : 0,
            freshness: writable == nil ? 0 : 1,
            evidence: evidence,
            observedAt: generatedAt,
            receivedAt: generatedAt
        )
        self.category = writable.map { $0 ? .open : .closed } ?? .unknown
    }

    private enum CodingKeys: String, CodingKey { case category, metrics, writable }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let metrics = try container.decode(BodyBeliefMetrics.self, forKey: .metrics)
        let writable = try container.decode(Bool.self, forKey: .writable)
            && metrics.evidence.contains { $0.evidenceClass == .approvalStore }
        self.metrics = metrics
        self.writable = writable
        self.category = metrics.uncertainty >= 0.75 ? .unknown : (writable ? .open : .closed)
    }
}
