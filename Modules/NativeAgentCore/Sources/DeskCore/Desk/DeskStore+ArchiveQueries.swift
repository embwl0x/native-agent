import NativeAgentShared
import Darwin
import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskStore+ArchiveQueries.swift` | Locked hierarchy queries and archive reads; carried settlement can update an existing archive receipt. |
extension DeskStore {
    private func replaceArchiveRecord(_ record: ArchiveRecord) async throws {
        let replacement = record.toJSON()
        let saved = try await DurableFiles.readJSONL(archivePath)
        var replaced = false
        var records = saved.compactMap { row -> JSONValue? in
            guard ArchiveRecord.fromJSON(row)?.handle == record.handle else { return row }
            guard !replaced else { return nil }
            replaced = true
            return replacement
        }
        if !replaced { records.append(replacement) }
        try DurableFiles.writeDataAtomicDurable(
            try DurableFiles.serializeJSONL(records), to: archivePath)
    }

    func recordCarriedNotes(_ notes: [String], for item: DeskItem, once: String) async throws {
        guard !notes.isEmpty else { return }
        guard MyQueueCarried.occurrenceDate(once) != nil else {
            throw PersistenceCoreError.ioFailure("The intention's settlement occurrence is unreadable.")
        }
        if try await liveState().items.contains(where: { $0.handle == item.handle }) {
            for note in notes {
                try await appendNoteIfAbsent(item.handle, marker: note, text: note, author: "agent",
                                             after: item.updatedAt, carriedOccurrence: once)
            }
            return
        }
        guard var archived = try await archivedRecords().last(where: { $0.handle == item.handle }) else {
            throw DeskError.unknownHandle(item.handle)
        }
        let before = archived.carriedNotes
        for note in notes {
            let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !archived.carriedNotes.contains(where: { $0.carriedOccurrence == once && $0.text == text }) else { continue }
            archived.carriedNotes.append(DeskNote(ts: DeskClock.nowISO(), text: text, author: "agent", carriedOccurrence: once))
        }
        if archived.carriedNotes != before {
            try await replaceArchiveRecord(archived)
            changeBus.emit(StoreChange(store: .desk, path: archivePath))
        }
    }
    public func liveState() async throws -> DeskState {
        try await DurableFiles.withFileLock(opsPath) {
            let key = Self.memoKey(opsPath)
            return try await Self.sharedLiveStateMemo.reading(key: key) { ticket in
                let before = Self.feedStamp(opsPath: opsPath, basePath: basePath)
                if let cached = await Self.sharedLiveStateMemo.lookup(key: key, stamp: before) {
                    return try inCurrentLife(cached)
                }
                let feed = try await readFeedUnlocked()
                let state = Self.compact(base: feed.base, feed.ops)
                if let before {
                    await Self.sharedLiveStateMemo.store(key: key, ticket: ticket, stamp: before, state: state) {
                        Self.feedStamp(opsPath: opsPath, basePath: basePath) == before
                    }
                }
                return try inCurrentLife(state)
            }
        }
    }
    package func readCirculation(at now: Date, locked: Bool) async throws -> DeskCirculation {
        if locked {
            return try await DurableFiles.withFileLock(opsPath) {
                try await circulateDesk(at: now, locked: true)
            }
        }
        return try await circulateDesk(at: now, locked: false)
    }

    private func circulateDesk(at now: Date, locked: Bool) async throws -> DeskCirculation {
        let key = Self.memoKey(opsPath)
        return try await Self.sharedLiveStateMemo.reading(key: key) { ticket in
            try await circulateDesk(at: now, locked: locked, key: key, ticket: ticket)
        }
    }

    private func circulateDesk(at now: Date, locked: Bool, key: String, ticket: LatestRead.Ticket) async throws -> DeskCirculation {
        let timeZoneID = TimeZone.current.identifier
        let life = try DataRootLife.current(in: dataRoot)
        let before = Self.feedStamp(opsPath: opsPath, basePath: basePath)
        if let before,
           let cached = await Self.sharedLiveStateMemo.lookupCirculation(
               key: key, ticket: ticket, stamp: before, lifeID: life, now: now, timeZoneID: timeZoneID,
               isCurrent: { Self.feedStamp(opsPath: opsPath, basePath: basePath) == before }
           ),
           locked || Self.feedStamp(opsPath: opsPath, basePath: basePath) == before {
            return cached
        }
        let raw: DeskState
        if !locked {
            raw = try await replayedStateUnlocked(remember: false)
        } else if let cached = await Self.sharedLiveStateMemo.lookup(key: key, stamp: before) {
            raw = cached
        } else {
            let feed = try await readFeedUnlocked()
            raw = Self.compact(base: feed.base, feed.ops)
        }
        let state = inCurrentLife(raw, life: life)
        if let before {
            return await Self.sharedLiveStateMemo.storeCirculation(
                key: key, ticket: ticket, stamp: before, raw: raw, lifeID: life, state: state, now: now, timeZoneID: timeZoneID
            ) {
                Self.feedStamp(opsPath: opsPath, basePath: basePath) == before
            }
        }
        return DeskCirculation.build(state: state, now: now, timeZoneID: timeZoneID)
    }

    public func liveStateUnlocked() async throws -> DeskState {
        try inCurrentLife(try await replayedStateUnlocked(remember: false))
    }

    package func replayedStateUnlocked(remember: Bool) async throws -> DeskState {
        let key = Self.memoKey(opsPath)
        guard remember else { return try await replayedStateUnlocked(key: key, ticket: nil) }
        return try await Self.sharedLiveStateMemo.reading(key: key) { ticket in
            try await replayedStateUnlocked(key: key, ticket: ticket)
        }
    }

    private func replayedStateUnlocked(key: String, ticket: LatestRead.Ticket?) async throws -> DeskState {
        let before = Self.feedStamp(opsPath: opsPath, basePath: basePath)
        if let cached = await Self.sharedLiveStateMemo.lookup(key: key, stamp: before) { return cached }
        let feed = try await readFeedUnlocked()
        let state = Self.compact(base: feed.base, feed.ops)
        guard let before, Self.feedStamp(opsPath: opsPath, basePath: basePath) == before else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if let ticket {
            await Self.sharedLiveStateMemo.store(key: key, ticket: ticket, stamp: before, state: state) {
                Self.feedStamp(opsPath: opsPath, basePath: basePath) == before
            }
        }
        return state
    }
    func inCurrentLife(_ saved: DeskState) throws -> DeskState {
        inCurrentLife(saved, life: try DataRootLife.current(in: dataRoot))
    }

    private func inCurrentLife(_ saved: DeskState, life: String) -> DeskState {
        var state = saved
        for index in state.items.indices where !state.items[index].status.isTerminal {
            if let ending = state.items[index].pursuit?.ending,
               let step = saved.items.first(where: { $0.handle == ending.handle })?.step,
               DataRootLife.life(of: step.lifeID) != life {
                state.items[index].pursuit?.ending = nil
            }
            var stopped = false
            if var record = state.items[index].continuation,
               ![.complete, .canceled].contains(record.state), DataRootLife.life(of: record.lifeID) != life {
                record.state = .stopped
                record.reason = DataRootLife.stoppedReason
                state.items[index].continuation = record
                stopped = true
            }
            if let last = state.items[index].refs.lastIndex(where: { if case .step = $0.kind { return true }; return false }),
               case .step(var step) = state.items[index].refs[last].kind, DataRootLife.life(of: step.lifeID) != life {
                step.status = .stopped
                step.reason = DataRootLife.stoppedReason
                state.items[index].refs[last].kind = .step(step)
                stopped = true
            }
            if stopped {
                state.items[index].status = .blocked
                state.items[index].blockedReason = DataRootLife.stoppedReason
                state.items[index].waitingOn = "owner"
            }
        }
        return state
    }
    static let sharedLiveStateMemo = DeskLiveStateMemo()
    static func memoKey(_ opsPath: URL) -> String {
        opsPath.resolvingSymlinksInPath().path
    }
    static func feedStamp(opsPath: URL, basePath: URL) -> DeskLiveStateMemo.FeedStamp? {
        guard let ops = SnapshotTailOpLog.fileStamp(opsPath),
              let base = SnapshotTailOpLog.fileStamp(basePath) else { return nil }
        return DeskLiveStateMemo.FeedStamp(ops: ops, base: base)
    }
    public func archivedRecords() async throws -> [ArchiveRecord] {
        let raw = try await DurableFiles.readJSONL(archivePath)
        var records: [ArchiveRecord] = []
        records.reserveCapacity(raw.count)
        for (index, value) in raw.enumerated() {
            guard let record = ArchiveRecord.fromJSON(value) else {
                throw PersistenceCoreError.ioFailure("""
                    Desk archive history unavailable at \(archivePath.path): record \(index + 1) is not a complete archive record. Original \
                    bytes retained; repair the named record before reading or changing archive history.
                    """)
            }
            records.append(record)
        }
        return records
    }
    public static func descendants(of handle: String, in state: DeskState, maxDepth: Int = .max) -> [DeskItem] {
        descendants(of: handle, in: Dictionary(grouping: state.items, by: \.parent), maxDepth: maxDepth)
    }
    public static func descendants(of handle: String, in children: [String?: [DeskItem]], maxDepth: Int = .max) -> [DeskItem] {
        var out: [DeskItem] = []
        var seen: Set<String> = [handle]
        var frontier = (children[.some(handle)] ?? []).filter { seen.insert($0.handle).inserted }
        var depth = 0
        while !frontier.isEmpty, depth < maxDepth {
            depth += 1
            out.append(contentsOf: frontier)
            frontier = frontier.flatMap { children[.some($0.handle)] ?? [] }.filter { seen.insert($0.handle).inserted }
        }
        return out
    }
    public static func terminalParentsWithNonTerminalDescendants(in state: DeskState) -> [DeskItem] {
        let children = Dictionary(grouping: state.items, by: \.parent)
        return state.items.filter { $0.status.isTerminal
            && descendants(of: $0.handle, in: children).contains(where: { !$0.status.isTerminal }) }
    }
    public static func openAgentPursuitCount(in state: DeskState) -> Int {
        openAgentPursuits(in: state).count
    }
    static func openAgentPursuits(in state: DeskState) -> [DeskItem] {
        state.items.filter { $0.origin == .agent && $0.kind == .project && !$0.status.isTerminal }
    }
    private static func pursuitCapRefusal(in state: DeskState) -> DeskError? {
        let open = openAgentPursuits(in: state)
        guard open.count >= maxOpenAgentPursuits else { return nil }
        return .pursuitCapReached(open: open.map { "desk.\($0.alias) “\($0.title.count > 80 ? String($0.title.prefix(79)) + "…" : $0.title)”" })
    }
    static func validatePursuitInvariants(
        _ op: DeskOp,
        in state: DeskState,
        viaGenericPath: Bool
    ) throws {
        switch op.body {
        case let .createItem(_, kind, project, _, parent, _, _, _, origin, pursuit, _):
            if viaGenericPath, Self.equivalentDeskText(project) == MyQueue.project {
                throw DeskError.queueCreationRequiresQueuePath
            }
            guard origin == .agent else { return }
            if !viaGenericPath, kind == .plan, project == MyQueue.project, parent == nil, pursuit == nil { return }
            throw DeskError.genericPathCannotCreateAgent(handle: op.handle)
        case let .openPursuit(_, _, _, _, pursuit, _):
            if viaGenericPath {
                throw DeskError.genericPathCannotCreateAgent(handle: op.handle)
            }
            if let reason = pursuit.validationError() {
                if reason.hasPrefix("dossier") {
                    throw DeskError.pursuitDossierInvalid(reason: reason)
                }
                throw DeskError.pursuitFieldMissing(reason: reason)
            }
            if let refusal = pursuitCapRefusal(in: state) { throw refusal }
        case let .reserveWorkAttempt(attemptId, lane, day, _):
            guard let item = state.items.first(where: { $0.handle == op.handle }),
                  !item.status.isTerminal, item.isPursuit == (lane == .pursuit) else {
                throw DeskError.unknownHandle(op.handle)
            }
            if state.hasWorkSlot(handle: op.handle, id: attemptId) { return }
            if lane == .pursuit {
                guard let expiry = item.pursuitExpiresAt, let admitted = DeskClock.parseISO(op.ts), admitted < expiry else {
                    throw DeskError.workReservationNotReady(handle: op.handle)
                }
            }
            guard item.status != .blocked, DeskSequencing.compute(state).byHandle[op.handle]?.isReady == true else {
                throw DeskError.workReservationNotReady(handle: op.handle)
            }
            let limit = lane == .pursuit ? maxWorkSessionsPerPursuitPerDay : 1
            if state.workSessions(on: day, handle: op.handle) >= limit {
                throw DeskError.workSessionCapReached(scope: lane == .pursuit ? "per-pursuit (2/day)" : "per-owner-item (1/day)",
                    limit: limit, handle: op.handle)
            }
            if state.workSessions(on: day) >= maxWorkSessionsGlobalPerDay {
                throw DeskError.workSessionCapReached(scope: "workshop (6/day)", limit: maxWorkSessionsGlobalPerDay, handle: op.handle)
            }
        case let .completeWorkAttempt(attemptId, _, _, _):
            guard let item = state.items.first(where: { $0.handle == op.handle }),
                  let attempt = item.workAttempts.first(where: { $0.attemptId == attemptId }) else {
                throw DeskError.unknownReservation(reservationId: attemptId, handle: op.handle)
            }
            if attempt.completedAt != nil {
                throw DeskError.reservationAlreadyComplete(reservationId: attemptId, handle: op.handle)
            }
        case let .handOffWorkReceipt(reservationId):
            guard let item = state.items.first(where: { $0.handle == op.handle }) else {
                throw DeskError.unknownHandle(op.handle)
            }
            let completed = item.workAttempts.first(where: { $0.attemptId == reservationId })?.completedAt
            guard completed != nil else {
                throw DeskError.unknownReservation(reservationId: reservationId, handle: op.handle)
            }
        case let .setStatus(status, _, _, _, _, _):
            guard !status.isTerminal,
                  let item = state.items.first(where: { $0.handle == op.handle }),
                  item.origin == .agent, item.kind == .project,
                  item.status.isTerminal else { return }
            if let refusal = pursuitCapRefusal(in: state) { throw refusal }
        default:
            break
        }
    }
    static func validateHierarchyTransition(
        _ op: DeskOp,
        in state: DeskState
    ) throws {
        switch op.body {
        case let .createItem(_, _, _, _, parent, _, _, _, _, _, _):
            guard let parent else { return }
            guard state.items.contains(where: { $0.handle == parent }) else {
                throw DeskError.unknownHandle(parent)
            }
            if let terminal = terminalAncestor(startingAt: parent, in: state) {
                throw DeskError.childRefusedTerminalParent(parentHandle: terminal.handle)
            }
        case let .setStatus(status, _, _, _, _, laneOf):
            if let laneOf {
                guard laneOf != op.handle else {
                    throw DeskError.laneOfSelf(handle: op.handle)
                }
                guard state.items.contains(where: { $0.handle == laneOf }) else {
                    throw DeskError.laneOfUnknown(handle: op.handle, laneOf: laneOf)
                }
            }
            if status.isTerminal {
                try rejectTerminalParentWithOpenDescendant(op.handle, in: state)
            } else if let item = state.items.first(where: { $0.handle == op.handle }),
                      let parent = item.parent,
                      let terminal = terminalAncestor(startingAt: parent, in: state) {
                throw DeskError.nonTerminalStatusRefusedTerminalAncestor(
                    handle: op.handle,
                    ancestorHandle: terminal.handle
                )
            }
        case .vetoPursuit:
            try rejectTerminalParentWithOpenDescendant(op.handle, in: state)
        case .closeItem:
            if let item = state.items.first(where: { $0.handle == op.handle }),
               item.status.isTerminal {
                throw DeskError.closeRefusedTerminal(handle: op.handle, status: item.status)
            }
            try rejectTerminalParentWithOpenDescendant(op.handle, in: state)
        case .archiveItem:
            throw DeskError.directArchiveRequiresGuardedPath(handle: op.handle)
        default:
            break
        }
    }
    private static func rejectTerminalParentWithOpenDescendant(
        _ handle: String,
        in state: DeskState
    ) throws {
        if let nonTerminal = descendants(of: handle, in: state).first(where: { !$0.status.isTerminal }) {
            throw DeskError.terminalStatusRefusedNonTerminalChild(
                handle: handle,
                childHandle: nonTerminal.handle
            )
        }
    }
    private static func terminalAncestor(startingAt handle: String, in state: DeskState) -> DeskItem? {
        var byHandle = Dictionary(state.items.map { ($0.handle, $0) }, uniquingKeysWith: { first, _ in first })
        var current: String? = handle
        var seen: Set<String> = []
        while let handle = current,
              seen.insert(handle).inserted,
              let item = byHandle.removeValue(forKey: handle) {
            if item.status.isTerminal { return item }
            current = item.parent
        }
        return nil
    }
}
