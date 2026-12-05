import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `REMTombstoneStore.swift` | Fingerprint denials and read and write checked REM tombstones |

/// Keep tombstone fingerprint normalization stable so durable rejection identity cannot drift.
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

/// Unreadable rejection state must abort so rejected lessons cannot return or be erased by a later write.
public enum REMTombstoneStoreError: Error, LocalizedError, Equatable, Sendable {
    case unreadable(path: String)
    case malformed(path: String)

    public var errorDescription: String? {
        switch self {
        case .unreadable(let path):
            return "REM tombstones at \(path) could not be read; preserving the file and aborting the pass"
        case .malformed(let path):
            return "REM tombstones at \(path) are malformed; preserving the file and aborting the pass"
        }
    }
}

public actor REMTombstoneStore {
    private let path: URL

    public init(dataRoot: URL = PersistenceCore.defaultDataRoot()) {
        let dir = dataRoot.appendingPathComponent("body", isDirectory: true)
        self.path = dir.appendingPathComponent(".rem_tombstones.json")
    }

    /// Only missing storage means no tombstones; unreadable rejection authority remains unavailable.
    public func loadAll() throws -> [String: REMTombstoneRecord] {
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch CocoaError.fileReadNoSuchFile {
            return [:]
        } catch {
            throw REMTombstoneStoreError.unreadable(path: path.path)
        }
        do { return try JSONDecoder().decode([String: REMTombstoneRecord].self, from: data) }
        catch { throw REMTombstoneStoreError.malformed(path: path.path) }
    }

    private func saveAll(_ dict: [String: REMTombstoneRecord]) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try enc.encode(dict)
        try SwiftNativePersistenceCore.writeDataAtomicDurable(data, to: path)
    }

    public func record(_ proposal: REMProposalRow, reason: String) async throws {
        let proposedText = proposal.proposalText
        let fp = _tombstone_fp(proposedText)
        let isoNow = ISO8601DateFormatter().string(from: Date())
        let record = REMTombstoneRecord(
            rejected_at: isoNow,
            target_doc: proposal.targetDoc,
            reason: reason,
            preview: String(proposedText.prefix(200))
        )
        try await SwiftNativePersistenceCore.withFileLock(path) {
            var dict = try await self.loadAll()
            dict[fp] = record
            try await self.saveAll(dict)
        }
    }

    /// Reload denials after model work so concurrent rejections apply to the whole batch.
    public func filterTombstoned(_ proposals: [REMProposalRow]) throws -> [REMProposalRow] {
        guard !proposals.isEmpty else { return [] }
        let dict = try loadAll()
        return proposals.filter { dict[_tombstone_fp($0.proposalText)] == nil }
    }
}
