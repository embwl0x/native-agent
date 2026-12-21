import NativeAgentShared
import Darwin
import Foundation
import OSLog
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskJournal.swift` | Locked multi-op `commitUnlocked`, ordered stamps, feed integrity and compaction |
extension DeskStore {
    @discardableResult
    public func append(_ op: DeskOp) async throws -> DeskOp {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = Self.compact(base: feed.base, feed.ops)
            return try await commitUnlocked([op], feed: feed, validateStamped: { stamped in
                try Self.validateHierarchyTransition(stamped, in: state)
                try Self.validatePursuitInvariants(stamped, in: state, viaGenericPath: true)
            }).ops[0]
        }
    }
    @discardableResult
    func appendValidated(_ op: DeskOp, sources: [String] = [], reviewedAtRevision: String? = nil) async throws -> DeskOp {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = Self.compact(base: feed.base, feed.ops)
            guard let item = state.items.first(where: { $0.handle == op.handle }) else {
                throw DeskError.unknownHandle(op.handle)
            }
            if let reviewedAtRevision, item.updatedAt != reviewedAtRevision || item.status.isTerminal {
                throw ToolFailureError("This work changed during review. Read the current evidence before noting it.", effects: .none)
            }
            try Self.validateHierarchyTransition(op, in: state)
            try Self.validatePursuitInvariants(op, in: state, viaGenericPath: false)
            var ops: [DeskOp] = []
            if case .setStatus(.todo, _, _, _, _, _) = op.body {
                if var record = item.continuation, ![.complete, .canceled].contains(record.state),
                   try !DataRootLife.isCurrent(record.lifeID, in: dataRoot) {
                    record.lifeID = try DataRootLife.current(in: dataRoot)
                    record.state = .ready
                    record.reason = nil
                    record.runID = UUID().uuidString
                    record.revision = UUID().uuidString
                    record.originRunID = record.runID
                    record.pending = []
                    record.settled = []
                    record.response = nil
                    record.resumeCount = 0
                    record.nextRunAt = Date()
                    ops.append(DeskOp(handle: op.handle, body: .setContinuation(record: record)))
                }
                if var step = item.step, try !DataRootLife.isCurrent(step.lifeID, in: dataRoot) {
                    step.lifeID = try DataRootLife.current(in: dataRoot)
                    step.status = nil
                    step.reason = nil
                    ops.append(DeskOp(handle: op.handle, body: .addRef(ref: DeskRef(kind: .step(step)))))
                }
            }
            let index = ops.count
            var stamped = op
            if case .setStatus(let status, _, _, _, _, let lane) = op.body, status.isTerminal, lane != nil || item.laneOf != nil {
                stamped.endingSources = sources
            }
            ops.append(stamped)
            return try await commitUnlocked(ops, feed: feed).ops[index]
        }
    }
    @discardableResult
    func commitUnlocked(
        _ ops: [DeskOp],
        feed: DeskFeed,
        atomicBatch: Bool = false,
        replacingTail: Data? = nil,
        didAppend: @Sendable () -> Void = {},
        validateStamped: @Sendable (DeskOp) throws -> Void = { _ in }
    ) async throws -> (state: DeskState, ops: [DeskOp]) {
        precondition(!ops.isEmpty)
        var floor = feed.maxCommittedTs
        let stamped = ops.map { op in
            var stamped = op
            stamped.ts = DeskClock.commitStamp(notBefore: floor)
            floor = stamped.ts
            return stamped
        }
        for op in stamped {
            try validateStamped(op)
            switch op.body {
            case let .setNotify(policy), let .openPursuit(_, _, _, _, _, policy):
                if let trigger = NotifyPolicy.unsupportedTrigger(in: policy.on) {
                    throw DeskError.notifyTriggerUnsupported(trigger)
                }
            default:
                break
            }
        }
        try DeskOp.requireComplete(stamped)
        try await appendOpsUnlocked(stamped, atomicBatch: atomicBatch, fileOpCount: feed.fileOpCount, replacingTail: replacingTail)
        didAppend()
        changeBus.emit(StoreChange(store: .desk, path: opsPath))
        var next = DeskFeed(
            base: feed.base, ops: feed.ops + stamped,
            fileOpCount: feed.fileOpCount, integrity: feed.integrity
        )
        next.noteAppendedRows(stamped.count)
        let reduction = Reduction(base: next.base, next.ops)
        let retentionDay = reduction.retentionDay
        let state = reduction.state(retainingWorkOn: retentionDay)
        if replacingTail == nil {
            do {
                try await compactIfNeededUnlocked(state: state, retentionDay: retentionDay, feed: next)
            } catch {
                Logger(subsystem: "NativeAgent", category: "DeskJournal").error(
                    "Desk append committed. Compaction did not finish at \(opsPath.path, privacy: .private): \(error.localizedDescription, privacy: .private)"
                )
            }
        }
        return (state, stamped)
    }
    private func appendOpsUnlocked(_ ops: [DeskOp], atomicBatch: Bool, fileOpCount: Int, replacingTail: Data?) async throws {
        Self.truthRevision.withLock { $0 += 1 }
        defer { Self.truthRevision.withLock { $0 += 1 } }
        let rows = ops.map { $0.toJSON() }
        guard atomicBatch || replacingTail != nil else { return try await DurableFiles.appendJSONLDurable(rows, to: opsPath) }
        var tail: Data
        if let replacingTail {
            tail = replacingTail
        } else {
            do { tail = try Data(contentsOf: opsPath) }
            catch CocoaError.fileReadNoSuchFile where fileOpCount == 0 { tail = Data() }
        }
        if let last = tail.last, last != 0x0A { tail.append(0x0A) }
        tail.append(try DurableFiles.serializeJSONL(rows))
        try Task.checkCancellation()
        do { try DurableFiles.writeDataAtomicDurable(tail, to: opsPath) }
        catch {
            changeBus.emit(StoreChange(store: .desk, path: opsPath))
            throw error
        }
    }
    func readOpsWithIntegrityUnlocked() async throws -> (ops: [DeskOp], integrity: SnapshotTailOpLog.OpLogIntegrity) {
        let (raw, report): ([JSONValue], JSONLReadReport)
        do { (raw, report) = try await DurableFiles.readJSONLReporting(opsPath) }
        catch is CancellationError { throw CancellationError() }
        catch { throw DeskError.journalUnavailable(path: opsPath.path, reason: error.localizedDescription) }
        let ops = raw.compactMap(DeskOp.fromJSON)
        let damaged = report.malformedLineCount + raw.count - ops.count
        guard damaged == 0, !report.trailingPartialLine else {
            let rows = damaged == 1 ? "1 damaged line" : "\(damaged) damaged lines"
            throw DeskError.journalUnavailable(path: opsPath.path,
                reason: "\(rows); partial tail: \(report.trailingPartialLine)")
        }
        let integrity = SnapshotTailOpLog.OpLogIntegrity(
            malformedLineCount: report.malformedLineCount,
            undecodableRowCount: raw.count - ops.count,
            trailingPartialLine: report.trailingPartialLine,
            physicalRowCount: report.physicalLineCount
        )
        SnapshotTailOpLog.noteIntegrity(integrity, feed: Self.logLabel, path: opsPath)
        return (ops, integrity)
    }
    public func opLogHealth() async throws -> SnapshotTailOpLog.OpLogHealth {
        let integrity = try await opLogIntegrity()
        return SnapshotTailOpLog.OpLogHealth(
            feed: Self.logLabel,
            path: opsPath,
            physicalRowCount: integrity.physicalRowCount,
            byteCount: try SnapshotTailOpLog.OpLogHealth.fileSize(opsPath),
            compactionThreshold: opsCompactionThreshold,
            integrity: integrity
        )
    }
    public func opLogIntegrity() async throws -> SnapshotTailOpLog.OpLogIntegrity {
        let (rows, report) = try await DurableFiles.readJSONLReporting(opsPath)
        return SnapshotTailOpLog.OpLogIntegrity(
            malformedLineCount: report.malformedLineCount,
            undecodableRowCount: rows.reduce(0) { $0 + (DeskOp.fromJSON($1) == nil ? 1 : 0) },
            trailingPartialLine: report.trailingPartialLine,
            physicalRowCount: report.physicalLineCount)
    }
    func readFeedUnlocked() async throws -> DeskFeed {
        let (ops, integrity) = try await readOpsWithIntegrityUnlocked()
        try Self.validateAliasDomain(base: nil, ops: ops)
        let base = try readBaseUnlocked()
        return Self.feed(base: base, ops: ops, integrity: integrity)
    }
    func readBaseUnlocked() throws -> DeskCompactionBase? {
        let data: Data
        do { data = try Data(contentsOf: basePath) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw DeskError.compactionBaseUnreadable(path: basePath.path) }
        guard let raw = try? JSONValue.parse(data), let base = DeskCompactionBase.fromJSON(raw) else {
            throw DeskError.compactionBaseCorrupt(path: basePath.path)
        }
        do { try Self.validateAliasDomain(base: base, ops: []) }
        catch { throw DeskError.compactionBaseCorrupt(path: basePath.path) }
        return base
    }
    static func feed(
        base: DeskCompactionBase?, ops: [DeskOp], integrity: SnapshotTailOpLog.OpLogIntegrity = .clean
    ) -> DeskFeed {
        let tail = base.map { SnapshotTailOpLog.dropCompactedPrefix(ops, lastCompactedOpId: $0.lastCompactedOpId, id: \.opId) } ?? ops
        return DeskFeed(base: base, ops: tail, fileOpCount: ops.count, integrity: integrity)
    }
    static func foldAliasHighWater(seed: [String: Int], ops: [DeskOp]) -> [String: Int] {
        var highWater = seed
        func bump(_ key: String, seq: Int?) {
            guard let seq else { return }
            highWater[key] = max(highWater[key] ?? 0, seq)
        }
        for op in ops {
            switch op.body {
            case let .createItem(alias, _, _, _, parent, _, _, _, _, _, _):
                if let parent {
                    bump(parent, seq: alias.split(separator: ".").last.flatMap { Int($0) })
                } else {
                    bump("", seq: Int(alias))
                }
            case let .openPursuit(alias, _, _, _, _, _):
                bump("", seq: Int(alias))
            default:
                break
            }
        }
        return highWater
    }
    static func foldLastNonTerminal(
        seed: [String: DeskNonTerminalRecord],
        ops: [DeskOp]
    ) -> [String: DeskNonTerminalRecord] {
        var records = seed
        for op in ops {
            switch op.body {
            case .createItem, .openPursuit:
                records[op.handle] = DeskNonTerminalRecord(status: .watch, blockedReason: nil, waitingOn: nil)
            case let .setStatus(status, blockedReason, waitingOn, _, _, _) where !status.isTerminal:
                records[op.handle] = DeskNonTerminalRecord(status: status, blockedReason: blockedReason, waitingOn: waitingOn)
            default:
                break
            }
        }
        return records
    }
}

extension DeskOp {
    static func requireComplete(_ ops: [DeskOp]) throws {
        for op in ops {
            let encoded = op.toJSON()
            guard let decoded = DeskOp.fromJSON(encoded), decoded.toJSON() == encoded else { throw DeskError.invalidOperation(token: op.op) }
        }
    }
}
