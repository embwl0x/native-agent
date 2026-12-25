import NativeAgentShared
import Darwin
import Foundation
import PersistenceCore
import NativeAgentCore
import Synchronization
// Blueprint: | `DeskStore+ArchiveQueries.swift` | Work seen from this life and with no wait that only words hold, hierarchy checks and archive reads; carried settlement can update an existing archive receipt. |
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
        if try await now.items.contains(where: { $0.handle == item.handle }) {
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
    func inCurrentLife(_ saved: DeskState, life: String) -> DeskState {
        var state = saved
        for index in state.items.indices where !state.items[index].status.isTerminal {
            state.items[index].takeUpWordWait(dataRoot: dataRoot)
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
    @concurrent package func archiveReading() async -> (records: [ArchiveRecord], issue: String?) {
        let rows: [JSONValue], report: JSONLReadReport
        do { (rows, report) = try await DurableFiles.readJSONLReporting(archivePath) }
        catch { return ([], "I couldn't read desk/desk_archive.jsonl. \(error.localizedDescription)") }
        let records = rows.compactMap(ArchiveRecord.fromJSON)
        let unread = report.physicalLineCount - records.count
        guard unread > 0 else { return (records, nil) }
        let count = unread == 1 ? "one row" : "\(unread) rows"
        return (records, "I couldn't read \(count) in desk/desk_archive.jsonl. Totals cover readable rows only.")
    }

    public func archivedRecords() async throws -> [ArchiveRecord] {
        let reading = await archiveReading()
        if let issue = reading.issue { throw PersistenceCoreError.ioFailure(issue) }
        return reading.records
    }

    package func archivedRecord(_ handle: String) async throws -> ArchiveRecord? {
        let reading = await archiveReading()
        if let record = reading.records.first(where: { $0.handle == handle }) { return record }
        if let issue = reading.issue { throw PersistenceCoreError.ioFailure(issue) }
        return nil
    }

    public static func descendants(of handle: String, in state: DeskState, maxDepth: Int = .max) -> [DeskItem] {
        descendants(of: handle, in: Dictionary(grouping: state.items, by: \.parent), maxDepth: maxDepth)
    }
    public static func descendants(of handle: String, in children: [String?: [DeskItem]], maxDepth: Int = .max) -> [DeskItem] {
        guard let first = children[handle], maxDepth > 0 else { return [] }
        var out: [DeskItem] = []
        var seen: Set<String> = [handle]
        var frontier = first.filter { seen.insert($0.handle).inserted }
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
    package static func agentPursuits(citing cares: Set<String>, in state: DeskState) -> [DeskItem] {
        state.items.filter { item in
            item.isPursuit && (item.pursuit?.evidence.citations ?? []).contains {
                if case .care(let id) = $0 { return cares.contains(id) }
                return false
            }
        }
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
        case let .reserveWorkAttempt(attemptId, lane, _, _):
            guard let item = state.items.first(where: { $0.handle == op.handle }),
                  !item.status.isTerminal, item.isPursuit == (lane == .pursuit) else {
                throw DeskError.unknownHandle(op.handle)
            }
            if state.hasWorkSlot(handle: op.handle, id: attemptId) { return }
            guard item.status != .blocked, DeskSequencing.compute(state).byHandle[op.handle]?.isReady == true else {
                throw DeskError.workReservationNotReady(handle: op.handle)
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
        while let handle = current, let item = byHandle.removeValue(forKey: handle) {
            if item.status.isTerminal { return item }
            current = item.parent
        }
        return nil
    }
}
