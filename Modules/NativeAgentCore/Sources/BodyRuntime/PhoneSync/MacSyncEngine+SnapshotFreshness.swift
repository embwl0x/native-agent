import Foundation
import PersistenceCore
import NativeAgentShared
import NativeAgentCore
import MindCore
import MacNerves
import DeskCore
import SenseCore
import ProviderRouting
import CommonCrypto
import CryptoKit
import AppKit
// Blueprint: | `MacSyncEngine+SnapshotFreshness.swift` | Manifest-derived stale-page accounting and group build outcomes; cancelled reads remain unavailable |

extension MacSyncEngine {
    enum SnapshotSkipReason: String {
        case failure
        case supersededPublication
    }

    nonisolated static func snapshotSkipReasonKey(_ page: String) -> String {
        "_reason.\(page)"
    }

    nonisolated static func snapshotSkipReason(for page: String, in skips: [String: String]) -> SnapshotSkipReason? {
        skips[snapshotSkipReasonKey(page)].flatMap(SnapshotSkipReason.init(rawValue:))
    }

    nonisolated static func decodeSnapshotSkipState(_ data: Data) throws -> [String: String] {
        var skips = try JSONDecoder().decode([String: String].self, from: data)
        skips.removeValue(forKey: "_observedAt")
        let version = skips.removeValue(forKey: "_version")
        let pages = skips.keys.filter { !$0.hasPrefix("_") }
        let reasonKeys = Set(skips.keys.filter { $0.hasPrefix("_reason.") })
        if version == "1", reasonKeys == Set(pages.map(snapshotSkipReasonKey)),
           pages.allSatisfy({ snapshotSkipReason(for: $0, in: skips) != nil }) {
            return skips
        }
        guard version == nil, reasonKeys.isEmpty else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid snapshot skip ledger version or page reason."))
        }
        for (page, detail) in skips where !page.hasPrefix("_") {
            let superseded = detail.hasPrefix("publish failed (") && detail.range(of: "): ").map {
                detail[$0.upperBound...] == "transient device sync error: CloudKit status write was superseded before sending."
            } == true
            skips[snapshotSkipReasonKey(page)] = (superseded ? SnapshotSkipReason.supersededPublication : .failure).rawValue
        }
        return skips
    }

    nonisolated static let snapshotStalenessFilename = "snapshot_staleness.json"

    nonisolated static func snapshotStalenessMarkerData(
        unresolvedGroups: [String: String]
    ) -> Data? {
        var groups = unresolvedGroups.filter { !$0.key.hasPrefix("_") }
        for (group, message) in NAMobileSnapshotGroup.stalenessMessages(unresolvedGroups) {
            groups["_message.\(group)"] = message
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try? encoder.encode(groups)
    }

    @discardableResult
    nonisolated static func updateSnapshotSkipState(
        currentSkips: [String: String],
        attemptedGroups: Set<String>,
        dataRoot: URL
    ) -> [String: String] {
        let url = ICloudSyncStatePaths.snapshotSkips(dataRoot: dataRoot)
        var unresolved: [String: String] = [:]
        do {
            unresolved = try decodeSnapshotSkipState(Data(contentsOf: url))
        } catch {
            if !Self.isNoSuchFileError(error) {
                let reason = """
                    Snapshot failure history is unavailable (\(error.localizedDescription)); restore access to icloud/snapshot_skips.json and rebuild phone \
                    snapshots.
                    """
                nativeLog("[MacSyncEngine] %@", reason)
                let stems = Set(NAMobileSnapshotGroup.allCases.flatMap(\.filenames).map {
                    URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
                })
                return Dictionary(uniqueKeysWithValues: stems.map { ($0, reason) })
            }
        }
        let prior = unresolved
        let stems = Set(NAMobileSnapshotGroup.allCases.flatMap(\.filenames).map {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent
        })
        let retired = Set(unresolved.keys.filter { !$0.hasPrefix("_") && !stems.contains($0) })
        for group in attemptedGroups.union(retired) {
            unresolved.removeValue(forKey: group)
            unresolved.removeValue(forKey: "_message.\(group)")
            unresolved.removeValue(forKey: snapshotSkipReasonKey(group))
        }
        for (group, reason) in currentSkips where group != "_observedAt" {
            unresolved[group] = reason
            if !group.hasPrefix("_") {
                let key = snapshotSkipReasonKey(group)
                unresolved[key] = currentSkips[key] ?? SnapshotSkipReason.failure.rawValue
            }
        }
        if unresolved != prior { persistSnapshotSkipState(unresolved, dataRoot: dataRoot) }
        return unresolved
    }

    nonisolated static func persistSnapshotSkipState(
        _ skips: [String: String],
        dataRoot: URL
    ) {
        let url = ICloudSyncStatePaths.snapshotSkips(dataRoot: dataRoot)
        guard !skips.isEmpty else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        var payload = skips
        payload["_version"] = "1"
        payload["_observedAt"] = ISO8601DateFormatter().string(from: Date())
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
            try DurableFiles.writeDataAtomicDurable(encoder.encode(payload), to: url)
        } catch {
            nativeLog("[MacSyncEngine] could not record snapshot skip state: %@", error.localizedDescription)
        }
    }
}

enum SnapshotGroupBuild: Sendable {
    case built(Data)
    case skipped(String)
}
