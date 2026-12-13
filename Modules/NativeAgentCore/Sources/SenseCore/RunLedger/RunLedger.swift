import PersistenceCore
import Foundation
import Darwin
import NativeAgentCore
import NativeAgentShared
// Blueprint: | `RunLedger.swift` | Cross-surface run evidence and retained completion ledger |


public enum RunLedger {
    public static let maxRetainedRuns = 500

    static let outputCap = 8_000
    static let errorCap = 4_000
    package static let relativePath = "runs/runs.json"
    package static let inspectionByteLimit = 12 * 1024 * 1024
    package static let repairShape = "This ledger holds RunRecord objects in a JSON array. Preserve every retained run and its original fields."

    package enum ReadError: Error { case oversized }

    package static func filePath(in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(relativePath)
    }

    @discardableResult
    public static func append(
        kind: String,
        status: String,
        output: String? = nil,
        error: String? = nil,
        createdAt: Date,
        durationSeconds: Double? = nil,
        dataRoot: URL = defaultDataRoot()
    ) async -> Experience.Ref? {
        let id = UUID().uuidString
        var row: [String: JSONValue] = [
            "id": .string(id),
            "kind": .string(kind),
            "status": .string(status),
            "createdAt": .string(NativeTimestampFormat.fractionalZulu(createdAt)),
        ]
        if let output { row["output"] = .string(Self.clip(output, cap: outputCap)) }
        if let error { row["error"] = .string(Self.clip(error, cap: errorCap)) }
        if let durationSeconds { row["durationSeconds"] = .double(durationSeconds) }
        let finalRow: JSONValue = .object(row)

        let path = filePath(in: dataRoot)
        return await settle { () -> Experience.Ref? in
            do {
                try await DurableFiles.withFileLock(path) {
                    var rows = try Self.readLedger(at: path)?.rows ?? []
                    _ = try Self.checkedRecords(in: [finalRow])
                    rows.insert(finalRow, at: 0)
                    if rows.count > maxRetainedRuns {
                        rows.removeLast(rows.count - maxRetainedRuns)
                    }
                    try await DurableFiles.writeJSON(.array(rows), to: path)
                }
                let reference = Experience.Ref(source: "run", id: id)
                await RepairOwed.settle(dataRoot, operation: ledgerOperation, evidence: reference).value
                return reference
            } catch {
                fputs("[RunLedger] append failed (run \(id), kind \(kind)): \(error)\n", stderr)
                await RepairOwed.owe(dataRoot, id: "run-ledger:" + id, kind: .run, operation: ledgerOperation, owner: path.path,
                               words: "Run \(id) (\(kind), \(status)) was not recorded in the run ledger: \(error.localizedDescription). "
                                   + "Its existing rows are untouched; repair or move aside \(path.path) and the next run records again.").value
                return nil
            }
        }
    }

    static let ledgerOperation = "runs.ledger.append"

    public static func records(from data: Data) throws -> [RunRecord] {
        try checkedLedger(from: data).records
    }

    package static func read(dataRoot: URL, forInspection: Bool = false) throws -> [RunRecord]? {
        try readLedger(at: filePath(in: dataRoot), forInspection: forInspection)?.records
    }

    private static func readLedger(at path: URL, forInspection: Bool = false) throws -> (rows: [JSONValue], records: [RunRecord])? {
        let descriptor = open(path.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else {
            var code = errno
            if code == ENOENT {
                var entry = stat()
                if unsafe lstat(path.path, &entry) != 0 {
                    code = errno
                    if code == ENOENT { return nil }
                }
            }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: path.path])
        }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? file.close() }
        var metadata = stat()
        guard unsafe fstat(descriptor, &metadata) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: path.path])
        }
        guard metadata.st_mode & S_IFMT == S_IFREG else {
            throw PersistenceCoreError.ioFailure("The run ledger is not a regular file at \(path.path).")
        }

        if forInspection {
            var data = Data()
            while let chunk = try file.read(upToCount: min(64 * 1024, inspectionByteLimit + 1 - data.count)), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= inspectionByteLimit else { throw ReadError.oversized }
            }
            return try checkedLedger(from: data)
        }
        return try checkedLedger(from: file.readToEnd() ?? Data())
    }

    private static func checkedLedger(from data: Data) throws -> (rows: [JSONValue], records: [RunRecord]) {
        guard case .array(let rows) = try JSONDecoder().decode(JSONValue.self, from: data) else {
            throw PersistenceCoreError.ioFailure("Not a run ledger (expected an array of runs)")
        }
        return (rows, try checkedRecords(in: rows))
    }

    private static func checkedRecords(in rows: [JSONValue]) throws -> [RunRecord] {
        try JSONDecoder().decode([RunRecord].self, from: JSONValue.array(rows).serializedData(pretty: false))
    }

    static func clip(_ text: String, cap: Int) -> String {
        guard text.count > cap else { return text }
        return String(text.prefix(cap)) + "\n[truncated \(text.count - cap) chars]"
    }

}
