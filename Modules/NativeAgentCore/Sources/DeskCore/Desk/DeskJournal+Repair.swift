import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import Synchronization
// Blueprint: | `DeskJournal+Repair.swift` | Preserve and repair the Desk under its journal lock |

extension DeskStore {
    package struct JournalRepair: Sendable {
        package let linesKept: Int
        package let linesSetAside: [JSONValue]
        package let linesAlreadyCompacted: [Int]
        package let itemsNoted: [String]
        package let preserved: [URL]
        package let rebuiltBase: Bool
        package var finishedCompaction = false
        package var compactionIssue: String? = nil
    }

    private struct RepairRow {
        let number: Int
        let bytes: Data
        let fields: [String: JSONValue]?
        let op: DeskOp?

        var handle: String? { fields?["handle"]?.stringValue }
        var timestamp: String? { fields?["ts"]?.stringValue }

        func setAside(_ reason: String) -> JSONValue {
            var result: [String: JSONValue] = ["line": .int(Int64(number)), "reason": .string(reason)]
            for key in ["op", "handle", "ts"] {
                result[key] = fields?[key]
            }
            return .object(result)
        }
    }

    package func repairJournal() async throws -> JournalRepair {
        try await DurableFiles.withFileLock(opsPath) {
            var result = try await repairJournalUnlocked()
            do { result.finishedCompaction = try await finishPendingCompactionUnlocked() }
            catch {
                guard !result.preserved.isEmpty else { throw error }
                result.compactionIssue = error.localizedDescription
            }
            return result
        }
    }

    private func repairJournalUnlocked() async throws -> JournalRepair {
        let base: DeskCompactionBase?
        let rebuilt: RetainedCompaction?
        do {
            base = try readBaseUnlocked()
            rebuilt = nil
        } catch DeskError.compactionBaseCorrupt {
            guard let retained = try? retainedCompactionUnlocked() else { throw DeskError.compactionRebuildUnavailable }
            rebuilt = retained
            base = retained.base
        } catch DeskError.compactionBaseUnreadable {
            throw DeskError.compactionRebuildUnavailable
        }

        let data: Data
        do { data = try Data(contentsOf: opsPath) }
        catch CocoaError.fileReadNoSuchFile { data = Data() }
        let rows = DurableFiles.physicalJSONLLines(data).enumerated().map { index, line in
            let raw: JSONValue?
            do {
                _ = try UTF8Span(validating: line.span)
                raw = try JSONValue.parseUTF8(line.bytes)
            } catch { raw = nil }
            return RepairRow(number: index + 1, bytes: line, fields: raw?.objectValue, op: raw.flatMap(DeskOp.fromJSON))
        }
        let parsed = rows.compactMap(\.op)
        let hasDamage = parsed.count != rows.count
        if rebuilt == nil && !hasDamage {
            try Self.validateAliasDomain(base: nil, ops: parsed)
            return JournalRepair(linesKept: rows.count, linesSetAside: [], linesAlreadyCompacted: [],
                                 itemsNoted: [], preserved: [], rebuiltBase: false)
        }
        let foldedOps = try parsed.isEmpty ? [:] : alreadyCompactedOps(base: base, rebuilt: rebuilt)
        var seen = Set(base?.state.items.map(\.handle) ?? [])
        var kept: [DeskOp] = []
        var replacement = Data()
        var discarded: [JSONValue] = []
        var datesByHandle: [String: [String]] = [:]
        var alreadyCompacted: [Int] = []
        for row in rows {
            let reason: String
            if let op = row.op {
                if let retained = foldedOps[op.opId] {
                    guard retained.contains(op) else { throw DeskError.compactionBoundaryUnavailable }
                    alreadyCompacted.append(row.number)
                    continue
                }
                guard op.opId != base?.lastCompactedOpId else { throw DeskError.compactionBoundaryUnavailable }
                switch op.body {
                case .createItem, .openPursuit: seen.insert(op.handle)
                default: break
                }
                if seen.contains(op.handle) {
                    kept.append(op)
                    replacement.append(row.bytes)
                    replacement.append(0x0A)
                    continue
                }
                reason = "orphan"
            } else {
                reason = row.fields == nil ? "unreadable_record" : "undecodable_operation"
            }
            discarded.append(row.setAside(reason))
            if let handle = row.handle {
                datesByHandle[handle, default: []].append(row.timestamp ?? "unknown time")
            }
        }
        try Self.validateAliasDomain(base: nil, ops: kept)
        let feed = Self.feed(base: base, ops: kept, integrity: .init(physicalRowCount: kept.count))
        let live = Self.compact(base: base, feed.ops).items.map(\.handle)
        let noted = live.filter { datesByHandle[$0] != nil }
        let date = DeskClock.dayStamp(Date())
        let notes = noted.map { handle in
            let dates = datesByHandle[handle, default: []].joined(separator: ", ")
            let text = "Desk records for this item from \(dates) could not be read or applied and were set aside on \(date). Its status may be stale."
            return DeskOp(handle: handle, body: .appendNote(text: text, author: "system"))
        }
        try DeskOp.requireComplete(notes)
        let baseData = try rebuilt?.base.toJSON().serializedData(pretty: true)
        let journalData = discarded.isEmpty && alreadyCompacted.isEmpty ? nil : replacement
        var preserved: [URL] = []
        try Task.checkCancellation()
        if baseData != nil {
            do { preserved.append(try DurableFiles.preserveDamagedFile(at: basePath)) }
            catch { throw DeskError.compactionRebuildUnavailable }
        }
        if journalData != nil { preserved.append(try DurableFiles.preserveDamagedFile(at: opsPath)) }
        if let baseData { try writeDeskRepairUnlocked(baseData, to: basePath) }
        if let journalData {
            if notes.isEmpty {
                try writeDeskRepairUnlocked(journalData, to: opsPath)
            } else {
                try await commitUnlocked(notes, feed: feed, replacingTail: journalData)
            }
        }
        return JournalRepair(linesKept: kept.count, linesSetAside: discarded, linesAlreadyCompacted: alreadyCompacted,
                             itemsNoted: noted, preserved: preserved, rebuiltBase: rebuilt != nil)
    }

    private func alreadyCompactedOps(
        base: DeskCompactionBase?, rebuilt: RetainedCompaction?
    ) throws -> [String: [DeskOp]] {
        guard let base else { return [:] }
        let retained: RetainedCompaction
        if let rebuilt {
            retained = rebuilt
        } else {
            guard let pending = SnapshotTailOpLog.fileStamp(pendingCompactionPath) else {
                throw DeskError.compactionBoundaryUnavailable
            }
            guard pending != .absent else { return [:] }
            guard let previous = try? retainedCompactionUnlocked() else { throw DeskError.compactionBoundaryUnavailable }
            retained = previous
        }
        let folded: ArraySlice<DeskOp>
        if retained.base.lastCompactedOpId == base.lastCompactedOpId {
            folded = retained.journal[...]
        } else if retained.seed?.lastCompactedOpId == base.lastCompactedOpId {
            let boundary = retained.journal.lastIndex { $0.opId == base.lastCompactedOpId }
            folded = retained.journal.prefix(boundary.map { $0 + 1 } ?? 0)
        } else {
            throw DeskError.compactionBoundaryUnavailable
        }
        return Dictionary(grouping: folded, by: \.opId)
    }

    private func writeDeskRepairUnlocked(_ data: Data, to path: URL) throws {
        Self.truthRevision.withLock { $0 += 1 }
        defer {
            Self.truthRevision.withLock { $0 += 1 }
            changeBus.emit(StoreChange(store: .desk, path: path))
        }
        try DurableFiles.writeDataAtomicDurable(data, to: path)
    }
}
