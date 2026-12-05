import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `SwiftNativeBrowserClient+RunStorage.swift` | Checked browser rows reject retired projection fields; terminal reads, byte preservation and pruning share the run lock |

extension SwiftNativeBrowserClient {
    @concurrent static func readCanonicalRuns(
        at runsPath: URL, malformed: any Error = BrowserOperationStoreError.corruptRunsDocument
    ) async throws -> [JSONValue] {
        let snapshot = try await readCanonicalSnapshot(at: runsPath, malformed: malformed)
        return snapshot.rows.enumerated().map { index, value in
            guard let issue = snapshot.failures[index] else { return value }
            return .object([
                "id": value.objectValue?["id"]?.stringValue.map(JSONValue.string) ?? .null,
                "name": .string(snapshot.name(index)), "status": .string("unavailable"),
                "error": .string(issue), "canonicalRow": .int(Int64(index + 1)),
                "blocksNewEffects": .bool(snapshot.uncertainRows.contains(index)),
                "outcomeKind": .string("outcome_unknown"),
            ])
        }
    }

    struct CanonicalRuns: Sendable {
        let rows: [JSONValue]
        let rawRows: [Data]
        let failures: [Int: String]
        let uncertainRows: Set<Int>

        func name(_ index: Int) -> String {
            if let id = rows[index].objectValue?["id"]?.stringValue, !id.isEmpty { return id }
            return "<row \(index + 1): missing id>"
        }
        func requireValid(_ index: Int) throws {
            if let issue = failures[index] { throw PersistenceCoreError.ioFailure(issue) }
        }
        func isDamaged(_ row: JSONValue) -> Bool { failures.keys.contains { rows[$0] == row } }
        var admissionIssue: String? {
            let issues = uncertainRows.sorted().compactMap { failures[$0] }
            return issues.isEmpty ? nil : issues.joined(separator: "\n")
        }
    }

    @concurrent static func readCanonicalSnapshot(
        at path: URL, malformed: any Error = BrowserOperationStoreError.corruptRunsDocument
    ) async throws -> CanonicalRuns {
        let data: Data
        do { data = try Data(contentsOf: path) }
        catch let error as CocoaError where error.isFileAbsent {
            return CanonicalRuns(rows: [], rawRows: [], failures: [:], uncertainRows: [])
        }
        // The canonical writer emits UTF-8. A different document encoding cannot be byte-spliced into that writer's output without corruption.
        guard String(data: data, encoding: .utf8) != nil, !data.contains(0) else {
            throw PersistenceCoreError.ioFailure("Browser runs at \(path.path) must be UTF-8 JSON; original bytes retained.")
        }
        let raw: JSONValue
        do { raw = try JSONValue.parse(data) }
        catch { throw PersistenceCoreError.ioFailure("Cannot decode \(path.path): \(error.localizedDescription); original bytes retained.") }
        guard case .array(let rows) = raw else { throw malformed }
        let rawRows = try rawArrayRows(data, count: rows.count)
        var identityCounts: [String: Int] = [:]
        var projectionCounts: [String: Int] = [:]
        for value in rows {
            if let id = value.objectValue?["id"]?.stringValue { identityCounts[id, default: 0] += 1 }
            if case .array(let entries)? = value.objectValue?["projectionOutbox"] {
                for entry in entries {
                    if let id = entry.objectValue?["id"]?.stringValue { projectionCounts[id, default: 0] += 1 }
                }
            }
        }
        var failures: [Int: String] = [:]
        var uncertainRows = Set<Int>()
        for (index, value) in rows.enumerated() {
            do {
                let row = try validateRun(value, canonical: true)
                guard let id = row["id"]?.stringValue, identityCounts[id] == 1 else {
                    throw BrowserOperationStoreError.invalidCanonicalRun(runID: row["id"]?.stringValue ?? "<missing id>", field: "duplicate identity")
                }
                for pending in try pendingProjections(value) {
                    let snapshot = try validateRun(pending.publicRun, canonical: false)
                    guard projectionCounts[pending.projectionID] == 1,
                          ["id", "url", "domain", "requestDigest", "createdAt", "approvalId"].allSatisfy({ snapshot[$0] == row[$0] }),
                          let status = snapshot["status"]?.stringValue, terminalStatuses.contains(status),
                          snapshot["completedAt"]?.stringValue != nil else {
                        throw BrowserOperationStoreError.invalidCanonicalRun(runID: id, field: "projection snapshot or duplicate projection identity")
                    }
                }
            } catch {
                let row = value.objectValue
                let id = row?["id"]?.stringValue
                let name = id.flatMap { $0.isEmpty ? nil : $0 } ?? "<row \(index + 1): missing id>"
                failures[index] = """
                    Browser run \(name) (row \(index + 1)) unavailable: \(error.localizedDescription) Original row bytes retained; repair this \
                    run in \(path.path) and reconcile its effects before repeating it.
                    """
                // Only explicit, parseable terminal evidence can exclude an in-flight effect. Missing or ambiguous identity cannot.
                let terminal = row?["status"]?.stringValue.map(terminalStatuses.contains) == true
                let completed = row?["completedAt"]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) != nil
                if !terminal || !completed || id == nil || id?.isEmpty == true || id.flatMap({ identityCounts[$0] }) != 1 {
                    uncertainRows.insert(index)
                }
            }
        }
        return CanonicalRuns(rows: rows, rawRows: rawRows, failures: failures, uncertainRows: uncertainRows)
    }

    /// Parse complete JSON before locating byte ranges so nested values and string escapes cannot split an element.
    private static func rawArrayRows(_ data: Data, count: Int) throws -> [Data] {
        let bytes = Array(data)
        var rows: [Data] = []
        var depth = 0, start: Int?
        var quoted = false, escaped = false
        for (index, byte) in bytes.enumerated() {
            if quoted {
                if escaped { escaped = false }
                else if byte == 92 { escaped = true }
                else if byte == 34 { quoted = false }
                continue
            }
            if depth == 1, byte == 44 || byte == 93 {
                if let begin = start { rows.append(Data(bytes[begin..<index])); start = nil }
                if byte == 93 { depth -= 1 }
                continue
            }
            if depth == 1, start == nil, ![9, 10, 13, 32].contains(byte) { start = index }
            if byte == 34 { quoted = true }
            else if byte == 91 || byte == 123 { depth += 1 }
            else if byte == 93 || byte == 125 { depth -= 1 }
        }
        guard rows.count == count else { throw BrowserOperationStoreError.corruptRunsDocument }
        return rows
    }

    /// Re-encode only valid siblings; splice damaged values from their exact bytes to preserve unknown fields.
    func writeCanonicalRuns(_ rows: [JSONValue], preserving snapshot: CanonicalRuns) throws {
        var damaged = snapshot.failures.keys.sorted()
        var data = Data("[\n".utf8)
        for (index, row) in rows.enumerated() {
            if index > 0 { data.append(contentsOf: ",\n".utf8) }
            if let offset = damaged.firstIndex(where: { snapshot.rows[$0] == row }) {
                data.append(snapshot.rawRows[damaged.remove(at: offset)])
            } else {
                data.append(try row.serializedData(pretty: true))
            }
        }
        guard damaged.isEmpty else { throw BrowserOperationStoreError.corruptRunsDocument }
        data.append(contentsOf: "\n]\n".utf8)
        try SwiftNativePersistenceCore.atomicWrite(data, to: runsPath)
    }

    /// Validate the writer's current shape before any reader can interpret missing evidence as a receipt or a completed projection.
    private static func validateRun(_ value: JSONValue, canonical: Bool) throws -> [String: JSONValue] {
        guard case .object(let row) = value else { throw BrowserOperationStoreError.corruptRunsDocument }
        let id = row["id"]?.stringValue ?? "<missing id>"
        func require(_ condition: Bool, _ field: String) throws {
            guard condition else { throw BrowserOperationStoreError.invalidCanonicalRun(runID: id, field: field) }
        }
        try require(id != "<missing id>" && !id.isEmpty && id.utf8.count <= 200
            && id == id.trimmingCharacters(in: .whitespacesAndNewlines), "id")
        guard let rawURL = row["url"]?.stringValue else {
            throw BrowserOperationStoreError.invalidCanonicalRun(runID: id, field: "url")
        }
        let parsed = try BrowserActionRoutes.ValidBrowserURL(rawURL)
        try require(row["domain"]?.stringValue == parsed.domain, "domain")
        let status = row["status"]?.stringValue
        try require(status == "running" || status == "waiting_approval" || status.map(terminalStatuses.contains) == true, "status")
        try require(row["dryRun"] == .bool(false) && row["visible"] == .bool(true), "dryRun/visible")
        try require(row["opened"]?.boolValue != nil || row["opened"] == .null, "opened")
        try require(row["approvalId"] == .null || row["approvalId"]?.stringValue?.isEmpty == false, "approvalId")
        for field in ["sourceReceipt", "screenshotReceipt"] {
            try require(row[field] == .null || row[field]?.objectValue != nil, field)
        }
        try require(row["requestDigest"]?.stringValue.map(isDigest) == true, "requestDigest")
        try require(
            row["verificationStatus"]?.stringValue.map { ["pending", "not_required", "satisfied", "failed"].contains($0) } == true, "verificationStatus")
        for field in ["createdAt", "updatedAt", "completedAt", "canceledAt", "deniedAt", "deadlineAt"] {
            if row[field] != nil || field == "createdAt" || field == "updatedAt" {
                try require(row[field]?.stringValue.flatMap(NativeTimestampFormat.parseISO8601FractionalFirst) != nil, field)
            }
        }
        if let seconds = row["deadlineSeconds"] {
            guard case .int(let count) = seconds, (1...86_400).contains(count) else {
                throw BrowserOperationStoreError.invalidCanonicalRun(runID: id, field: "deadlineSeconds")
            }
        }
        if let status, terminalStatuses.contains(status), status != "canceled" || row["completedAt"] != nil {
            try require(row["completedAt"]?.stringValue != nil, "completedAt")
        }
        if status == "canceled" { try require(row["canceledAt"]?.stringValue != nil, "canceledAt") }
        if status == "denied" { try require(row["deniedAt"]?.stringValue != nil, "deniedAt") }
        try require(["projectionId", "projectionState", "projectedAt"].allSatisfy { row[$0] == nil }, "retired projection fields")
        if canonical {
            if let counter = row["transitionSequence"] {
                guard case .int(let sequence) = counter, sequence > 0, sequence < Int64.max else {
                    throw BrowserOperationStoreError.invalidTransitionMetadata(runID: id)
                }
            } else {
                try require(status == "running" || status == "waiting_approval"
                    || (status == "canceled" && row["completedAt"] == nil), "transitionSequence")
            }
            if let entries = row["projectionOutbox"] {
                guard case .array(let outbox) = entries, case .int(let sequence)? = row["transitionSequence"],
                      Int64(outbox.count) <= sequence else {
                    throw BrowserOperationStoreError.invalidCanonicalRun(runID: id, field: "projectionOutbox")
                }
            }
        } else {
            try require(row["transitionSequence"] == nil && row["projectionOutbox"] == nil, "projection snapshot")
        }
        return row
    }

    static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    package static func terminalRun(id: String, at path: URL) async throws -> JSONValue? {
        guard !id.isEmpty else { return nil }
        let rows = try await readCanonicalRuns(at: path)
        guard let row = rows.first(where: { $0.objectValue?["id"]?.stringValue == id }),
              let status = row.objectValue?["status"]?.stringValue else {
            try requireIdentifiableRuns(rows)
            return nil
        }
        if status == "unavailable" {
            throw PersistenceCoreError.ioFailure(row.objectValue?["error"]?.stringValue ?? "Browser run \(id) unavailable")
        }
        guard terminalStatuses.contains(status),
              status != "canceled" || row.objectValue?["completedAt"]?.stringValue != nil else { return nil }
        return row
    }

    /// Without a matching row, unnamed damage cannot establish absence.
    static func requireIdentifiableRuns(_ rows: [JSONValue]) throws {
        for row in rows where row.objectValue?["status"] == .string("unavailable") {
            if row.objectValue?["id"]?.stringValue?.isEmpty != false {
                throw PersistenceCoreError.ioFailure(row.objectValue?["error"]?.stringValue ?? "An unidentified browser run is unavailable")
            }
        }
    }

    func withCanonicalRunsLock<T: Sendable>(
        _ operation: @Sendable () async throws -> T
    ) async throws -> T {
        // Every persistence conformer uses the same path lock.
        return try await SwiftNativePersistenceCore.withFileLock(runsPath, operation)
    }

    static let terminalStatuses: Set<String> = [
        "succeeded", "failed", "denied", "canceled",
    ]

    static func prunedCanonicalRuns(_ rows: [JSONValue], preserving snapshot: CanonicalRuns) throws -> [JSONValue] {
        guard rows.count > 200 else { return rows }
        var overflow = rows.count - 200
        var retained: [JSONValue] = []
        retained.reserveCapacity(min(rows.count, 200))
        for row in rows {
            if snapshot.isDamaged(row) { retained.append(row); continue }
            let status = row.objectValue?["status"]?.stringValue ?? ""
            let isEvictable = terminalStatuses.contains(status)
                && (status != "canceled" || row.objectValue?["completedAt"]?.stringValue != nil)
            let hasPendingProjection = try !pendingProjections(row).isEmpty
            if overflow > 0, isEvictable, !hasPendingProjection {
                overflow -= 1
                continue
            }
            retained.append(row)
        }
        guard overflow == 0 else { throw BrowserOperationStoreError.capacityExceeded }
        return retained
    }

    static func externalRun(_ value: JSONValue) throws -> JSONValue {
        var object = try JSONRow(value).fields
        object.removeValue(forKey: "transitionSequence")
        object.removeValue(forKey: "projectionOutbox")
        return .object(object)
    }

}
