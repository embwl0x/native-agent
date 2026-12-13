import Foundation
import NativeAgentShared
import SenseCore
import MindCore
// Blueprint: | `HorizonViolation.swift` | Name and retain missed horizon prediction evidence |

struct HorizonViolation: Codable {
    static let source = "organism"
    static let kind = "horizon.settled"
    let category: OrganismHorizonSourceKind

    var line: String {
        switch category {
        case .peerReply: "An expected peer reply fell through."
        case .statedPlan: "A stated plan fell through."
        case .openQuestion: "An expectation about an open question fell through."
        case .stagedApproval: "An expectation about a staged approval fell through."
        }
    }

    static func occurrence(_ row: OrganismPrediction, epoch: UInt64) -> String {
        let identity = row.horizon?.peerJobID == nil ? OrganismHorizonRegister.settlementVersion(row) : row.id
        return kind + "|" + SHA256Hex.of(utf8: "\(epoch)|\(identity)")
    }

    static func detail(_ row: OrganismPrediction, epoch: UInt64) throws -> ExperienceStore.Detail? {
        guard row.status == .violated, let category = row.horizon?.sourceKind else { return nil }
        return try .init(source: source, at: row.lastUpdatedAt, subject: String(epoch), kind: kind,
                         row: JSONEncoder().encode(Self(category: category)), once: occurrence(row, epoch: epoch))
    }
}
