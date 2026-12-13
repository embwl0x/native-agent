import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `BrowserClient+ReceiptOutbox.swift` | Stage, deliver and acknowledge browser transition receipts |

struct PendingBrowserReceipt: Sendable {
    let runID: String
    let projectionID: String
    let publicRun: JSONValue
}

extension BrowserClient {
    func projectPendingBrowserReceipts() async throws {
        let pending: [PendingBrowserReceipt] = try await withCanonicalRunsLock {
            let snapshot = try await Self.readCanonicalSnapshot(at: self.runsPath)
            return try snapshot.rows.enumerated().filter { snapshot.failures[$0.offset] == nil }
                .flatMap { try Self.pendingProjections($0.element) }
        }
        guard !pending.isEmpty else { return }
        try await appendDerivedOnce(pending, to: receiptsPath, label: "Browser.receipts") { projection in
            guard case .object(var receipt) = projection.publicRun else {
                throw BrowserOperationStoreError.corruptRunsDocument
            }
            receipt["transitionId"] = .string(projection.projectionID)
            return .object(receipt)
        }
        try await appendDerivedOnce(pending, to: nativeActionsReceiptsPath, label: "Browser.actionReceipts") { projection in
            let run = try BrowserRun(row: projection.publicRun)
            let receipt = NativeActionReceipt(browserRun: run, actionId: "browser.open_url", name: "Visible Browser URL", kind: "browser")
            guard let createdAt = receipt.createdAt else { throw JSONRow.Malformed.field("createdAt") }
            var fields: [String: JSONValue] = [
                "id": .string(receipt.id), "transitionId": .string(projection.projectionID),
                "actionId": .string(receipt.actionId), "status": .string(receipt.status),
                "approvalId": receipt.approvalId.map(JSONValue.string) ?? .null,
                "output": projection.publicRun, "createdAt": .string(createdAt),
            ]
            fields["name"] = receipt.name.map(JSONValue.string)
            fields["kind"] = receipt.kind.map(JSONValue.string)
            fields["dryRun"] = receipt.dryRun.map(JSONValue.bool)
            fields["detail"] = receipt.detail.map(JSONValue.string)
            return .object(fields)
        }
        for projection in pending {
            let fields = try JSONRow(projection.publicRun)
            let status = try fields.string("status")
            let createdAt = try fields.string("createdAt")
            let domain = try fields.string("domain")
            let url = try fields.string("url")

            try await TurnTracePersistLane(dataRootOverride: dataRoot).appendChecked(
                TurnTraceEvent(kind: "browser.action", title: domain, status: status, payload: .object([
                    "url": .string(url),
                    "status": .string(status),
                    "dryRun": .bool(false),
                ]), id: projection.projectionID, createdAt: createdAt, turn: nil), transitionId: projection.projectionID)
        }
        let projected = Set(pending.map(\.projectionID))
        try await withCanonicalRunsLock {
            let snapshot = try await Self.readCanonicalSnapshot(at: self.runsPath)
            var rows = snapshot.rows
            for index in rows.indices {
                guard snapshot.failures[index] == nil else { continue }
                guard case .object(var object) = rows[index],
                      case .array(let entries)? = object["projectionOutbox"] else { continue }
                let remaining = try entries.filter { entry in
                    guard let id = entry.objectValue?["id"]?.stringValue else {
                        throw BrowserOperationStoreError.corruptRunsDocument
                    }
                    return !projected.contains(id)
                }
                guard remaining.count != entries.count else { continue }
                if remaining.isEmpty { object.removeValue(forKey: "projectionOutbox") }
                else { object["projectionOutbox"] = .array(remaining) }
                rows[index] = .object(object)
            }
            try self.writeCanonicalRuns(rows, preserving: snapshot)
        }
    }

    private func appendDerivedOnce(
        _ pending: [PendingBrowserReceipt],
        to path: URL,
        label: String,
        value: @escaping @Sendable (PendingBrowserReceipt) throws -> JSONValue
    ) async throws {
        guard !pending.isEmpty else { return }
        let work: @Sendable () async throws -> Void = {
            let read = try await DurableFiles.tailJSONLReadReceipt(
                path, limit: JSONLLineCaps.actionReceipts, maxBytes: nil
            )
            guard read.malformedJSONRowCount == 0, !read.truncatedToByteWindow,
                  read.rows.allSatisfy({ if case .object = $0 { return true }; return false }),
                  read.physicalRowsScanned > 0 || read.bytesRead == 0 else {
                throw PersistenceCoreError.ioFailure(
                    "Browser projection cannot deduplicate \(path.path): its receipt feed is malformed or incomplete; existing bytes retained.")
            }
            var seen = Set(read.rows.compactMap { $0.objectValue?["transitionId"]?.stringValue })
            for projection in pending where !seen.contains(projection.projectionID) {
                try await appendPathOwnedJSONL(try value(projection), to: path, logLabel: label)
                seen.insert(projection.projectionID)
            }
        }
        try await DurableFiles.withFileLock(path, work)
    }

    static func stageProjection(
        on row: inout [String: JSONValue], status: String, at timestamp: String
    ) throws {
        guard let runID = row["id"]?.stringValue else { throw BrowserOperationStoreError.invalidIdentity }
        let sequence: Int64
        if let value = row["transitionSequence"] {
            guard case .int(let previous) = value, previous >= 0 else {
                throw BrowserOperationStoreError.invalidTransitionMetadata(runID: runID)
            }
            let (next, overflow) = previous.addingReportingOverflow(1)
            guard !overflow, next < Int64.max else {
                throw BrowserOperationStoreError.invalidTransitionMetadata(runID: runID)
            }
            sequence = next
        } else {
            sequence = 1
        }
        row["transitionSequence"] = .int(sequence)
        let projectionID = CausalTransitionEvidence.opaqueIdentity(
            "browser|\(runID)|\(sequence)|\(status)|\(timestamp)"
        )
        let snapshot = try externalRun(.object(row))
        var outbox: [JSONValue]
        if case .array(let existing)? = row["projectionOutbox"] {
            outbox = existing
        } else {
            outbox = []
        }
        outbox.append(.object([
            "id": .string(projectionID),
            "run": snapshot,
        ]))
        row["projectionOutbox"] = .array(outbox)
    }

    static func pendingProjections(_ row: JSONValue) throws -> [PendingBrowserReceipt] {
        guard case .object(let object) = row, let runID = object["id"]?.stringValue else {
            throw BrowserOperationStoreError.corruptRunsDocument
        }
        guard let entries = object["projectionOutbox"] else { return [] }
        guard case .array(let outbox) = entries else { throw BrowserOperationStoreError.corruptRunsDocument }
        return try outbox.map { entry in
            guard case .object(let fields) = entry, Set(fields.keys) == ["id", "run"],
                  let id = fields["id"]?.stringValue, isDigest(id),
                  let snapshot = fields["run"], case .object = snapshot else {
                throw BrowserOperationStoreError.invalidCanonicalRun(runID: runID, field: "projectionOutbox entry")
            }
            return PendingBrowserReceipt(runID: runID, projectionID: id, publicRun: snapshot)
        }
    }
}
