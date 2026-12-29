import NativeAgentShared
import Darwin
import Foundation
import OSLog
import PersistenceCore
import NativeAgentCore
import SenseCore
import Synchronization
// Blueprint: | `DeskJournal.swift` | Locked multi-op `commitUnlocked`, ordered stamps, feed integrity and compaction |
extension DeskStore {
    @discardableResult
    public func append(_ op: DeskOp) async throws -> DeskOp {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            return try await commitUnlocked([op], feed: feed, validateStamped: { stamped in
                try Self.validateHierarchyTransition(stamped, in: state)
                try Self.validatePursuitInvariants(stamped, in: state, viaGenericPath: true)
            }).ops[0]
        }
    }
    public struct Edit: Sendable {
        public let item: DeskItem
        public let op: DeskOp
    }

    func commitEdit(_ ops: [DeskOp], feed: DeskFeed, index: Int = 0) async throws -> Edit {
        let op = ops[index], state = feed.state
        guard let item = feed.reduction.item(op.handle) else { throw DeskError.unknownHandle(op.handle) }
        switch op.body {
        case .markNotified: break
        default: try checkHoldsUnlocked([item], in: state)
        }
        let written = try await commitUnlocked(ops, feed: feed, requestedIndex: index)
        guard let saved = written.state.items.first(where: { $0.handle == op.handle }) else { throw DeskError.unknownHandle(op.handle) }
        return Edit(item: saved, op: written.ops[index])
    }

    @discardableResult
    func appendValidated(_ op: DeskOp, note: String? = nil, sources: [String] = []) async throws -> Edit {
        try await DurableFiles.withFileLock(opsPath) {
            let feed = try await readFeedUnlocked()
            let state = feed.state
            guard let item = state.items.first(where: { $0.handle == op.handle }) else {
                throw DeskError.unknownHandle(op.handle)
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
            if let note { ops.append(DeskOp(handle: op.handle, body: .appendNote(text: note, author: "agent"))) }
            let index = ops.count
            var stamped = op
            if case .setStatus(let status, _, _, _, _, let lane) = op.body, status.isTerminal, lane != nil || item.laneOf != nil {
                stamped.endingSources = sources
            }
            ops.append(stamped)
            return try await commitEdit(ops, feed: feed, index: index)
        }
    }
    @discardableResult
    func commitUnlocked(
        _ ops: [DeskOp],
        feed: DeskFeed,
        requestedIndex: Int? = nil,
        didAppend: @Sendable () -> Void = {},
        validateStamped: @Sendable (DeskOp) throws -> Void = { _ in }
    ) async throws -> (state: DeskState, ops: [DeskOp]) {
        precondition(!ops.isEmpty)
        let life = try DataRootLife.current(in: dataRoot)
        var next = held.value?.feed ?? feed
        var floor = next.maxCommittedTs
        let turn = TurnTraceContext.turnId
        let continued = Set(ops.indices.filter { index in
            if let requestedIndex, index != requestedIndex { return false }
            let op = ops[index]
            guard let item = next.reduction.item(op.handle), item.isPursuit else { return false }
            switch op.body {
            case .setStatus(let status, _, _, _, _, _): return !status.isTerminal
            case .addRef, .appendNote, .updateTitle, .setBlockedOn, .setDeferUntil: return !item.status.isTerminal
            case .markHandled(_, let round): return !item.status.isTerminal && round?.outcome == .resumed
            default: return false
            }
        })
        var exchange: String?
        if let turn, !continued.isEmpty {
            do { exchange = try await DeskItem.ownerExchange(turn, in: dataRoot) }
            catch { nativeLog("[desk] I couldn't identify who continued this work: %@", error.localizedDescription) }
        }
        let rows = ops.enumerated().map { index, op in
            var stamped = op
            stamped.ts = DeskClock.commitStamp(notBefore: floor)
            stamped.turn = op.turn ?? turn
            if stamped.turn == turn, continued.contains(index) { stamped.continuedIn = exchange }
            floor = stamped.ts
            return stamped
        }
        for op in rows {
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
        let stamped = try DeskOp.asSaved(rows)
        let isAsLeft = held.value.map { $0.journal == SnapshotTailOpLog.fileStamp(opsPath) } == true
        held.takeOut()
        try await appendOpsUnlocked(stamped, fileOpCount: next.fileOpCount)
        next.append(stamped)
        let published = holdFolded(next, life: life, journal: isAsLeft ? SnapshotTailOpLog.fileStamp(opsPath) : nil)
        didAppend()
        changeBus.emit(StoreChange(store: .desk, path: opsPath))
        do {
            try await compactIfNeededUnlocked(next, life: life)
        } catch {
            Logger(subsystem: "NativeAgent", category: "DeskJournal").error(
                "Desk append committed. Compaction did not finish at \(opsPath.path, privacy: .private): \(error.localizedDescription, privacy: .private)"
            )
        }
        return (published.now, stamped)
    }
    private func appendOpsUnlocked(_ ops: [DeskOp], fileOpCount: Int) async throws {
        Self.truthRevision.withLock { $0 += 1 }
        defer { Self.truthRevision.withLock { $0 += 1 } }
        let rows = ops.map { $0.toJSON() }
        guard ops.count > 1 else { return try await DurableFiles.appendJSONLDurable(rows, to: opsPath) }
        var tail: Data
        do { tail = try Data(contentsOf: opsPath) }
        catch CocoaError.fileReadNoSuchFile where fileOpCount == 0 { tail = Data() }
        if let last = tail.last, last != 0x0A { tail.append(0x0A) }
        tail.append(try DurableFiles.serializeJSONL(rows))
        try Task.checkCancellation()
        do { try DurableFiles.writeDataAtomicDurable(tail, to: opsPath) }
        catch {
            changeBus.emit(StoreChange(store: .desk, path: opsPath))
            throw error
        }
    }
    func readOpsUnlocked() async throws -> (ops: [DeskOp], integrity: SnapshotTailOpLog.OpLogIntegrity) {
        let (rows, report): ([JSONValue], JSONLReadReport)
        do { (rows, report) = try await DurableFiles.readJSONLReporting(opsPath) }
        catch is CancellationError { throw CancellationError() }
        catch { throw DeskError.journalUnavailable(path: opsPath.path, reason: error.localizedDescription) }
        let ops = rows.map(DeskOp.reading)
        let integrity = SnapshotTailOpLog.OpLogIntegrity(
            malformedLineCount: report.malformedLineCount,
            undecodableRowCount: ops.count(where: \.isUnread),
            trailingPartialLine: report.trailingPartialLine,
            physicalRowCount: report.physicalLineCount
        )
        SnapshotTailOpLog.noteIntegrity(integrity, feed: Self.logLabel, path: opsPath)
        return (ops, integrity)
    }
    package func copiedItems() async throws -> [DeskItem] {
        let (ops, integrity) = try await readOpsUnlocked()
        guard integrity.isClean, !integrity.trailingPartialLine else {
            throw DeskError.journalUnavailable(path: opsPath.path, reason: "I couldn't verify the scheduled tasks in this copy.")
        }
        return try Self.feed(base: readBaseUnlocked(), ops: ops, integrity: integrity).state.items
    }

    public func opLogHealth() async throws -> SnapshotTailOpLog.OpLogHealth {
        let integrity = try await DurableFiles.withFileLock(opsPath) {
            let held = try await readHeldUnlocked()
            if let journal = held.journal, journal == SnapshotTailOpLog.fileStamp(opsPath) { return held.feed.integrity }
            return try await readOpsUnlocked().integrity
        }
        return SnapshotTailOpLog.OpLogHealth(
            feed: Self.logLabel,
            path: opsPath,
            physicalRowCount: integrity.physicalRowCount,
            byteCount: try SnapshotTailOpLog.OpLogHealth.fileSize(opsPath),
            compactionThreshold: opsCompactionThreshold,
            integrity: integrity
        )
    }
    func readBaseUnlocked() throws -> DeskCompactionBase? {
        let data: Data
        do { data = try Data(contentsOf: basePath) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw DeskError.compactionBaseUnreadable(path: basePath.path) }
        if let base = (try? JSONValue.parse(data)).flatMap(DeskCompactionBase.fromJSON) { return base }
        do { return try retainedBaseUnlocked() }
        catch { throw DeskError.compactionRebuildUnavailable }
    }
    static func feed(
        base: DeskCompactionBase?, ops: [DeskOp], integrity: SnapshotTailOpLog.OpLogIntegrity = .clean
    ) -> DeskFeed {
        let tail = base.map { base in ops.filter { $0.ts.isEmpty || $0.ts > base.state.generatedTs } } ?? ops
        return DeskFeed(base: base, ops: tail, fileOpCount: ops.count, integrity: integrity)
    }
}

extension DeskOp {
    @discardableResult
    static func asSaved(_ ops: [DeskOp]) throws -> [DeskOp] {
        try ops.map { op in
            let encoded = op.toJSON()
            guard !op.isUnread, let decoded = DeskOp.fromJSON(encoded), decoded.toJSON() == encoded else { throw DeskError.invalidOperation(token: op.op) }
            return decoded
        }
    }
}
