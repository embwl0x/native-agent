import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `REMTombstoneStore.swift` | Fingerprint denials and read and write checked REM tombstones |

public func _tombstone_fp(_ text: String) -> String {
    let pieces = text.lowercased()
        .split(whereSeparator: { $0.isWhitespace })
        .map(String.init)
    let normalized = pieces.joined(separator: " ")
    let digest = SHA256Hex.of(utf8: normalized)
    return String(digest.prefix(16))
}

public struct REMTombstoneRecord: Codable, Sendable, Equatable {
    public let rejected_at: String
    public let target_doc: String
    public let reason: String
    public let preview: String

    public init(rejected_at: String, target_doc: String, reason: String, preview: String) {
        self.rejected_at = rejected_at
        self.target_doc = target_doc
        self.reason = reason
        self.preview = preview
    }
}

public enum REMTombstoneStoreError: Error, LocalizedError, Equatable, Sendable {
    case malformed(path: String)

    public var errorDescription: String? {
        switch self {
        case .malformed(let path):
            return "REM tombstones at \(path) are malformed; preserving the file and aborting the pass"
        }
    }
}

public actor REMTombstoneStore {
    private let saved: Kept<[String: REMTombstoneRecord]>

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        let path = dataRoot.appendingPathComponent("body/.rem_tombstones.json")
        saved = .at(path, empty: [:], form: .json([.sortedKeys, .prettyPrinted]).namingDamage { _ in
            REMTombstoneStoreError.malformed(path: path.path)
        })
    }

    public func record(_ proposal: REMProposalRow, reason: String) async throws {
        let proposedText = proposal.proposalText
        let fp = _tombstone_fp(proposedText)
        let record = REMTombstoneRecord(
            rejected_at: NativeTimestampFormat.plainZulu(Date()),
            target_doc: proposal.targetDoc,
            reason: reason,
            preview: String(proposedText.prefix(200))
        )
        try saved.edit { $0[fp] = record }
    }

    public func filterTombstoned(_ proposals: [REMProposalRow]) throws -> [REMProposalRow] {
        guard !proposals.isEmpty else { return [] }
        let dict = try saved.read()
        return proposals.filter { dict[_tombstone_fp($0.proposalText)] == nil }
    }
}
