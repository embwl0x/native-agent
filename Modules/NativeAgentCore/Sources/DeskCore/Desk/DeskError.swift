import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `DeskError.swift` | Describe checked Desk failures |

public enum DeskError: Error, LocalizedError, Sendable, Equatable {
    case unknownHandle(String)
    case findingArchived(handle: String)
    case terminalStatusRefusedNonTerminalChild(handle: String, childHandle: String)
    case childRefusedTerminalParent(parentHandle: String)
    case nonTerminalStatusRefusedTerminalAncestor(handle: String, ancestorHandle: String)
    case directArchiveRequiresGuardedPath(handle: String)
    case queueCreationRequiresQueuePath
    case pursuitCapReached(open: [String])
    case pursuitCareCanceled(handle: String)
    case pursuitFieldMissing(reason: String)
    case pursuitDossierInvalid(reason: String)
    case genericPathCannotCreateAgent(handle: String)
    case notAPursuit(handle: String)
    case vetoRefusedTerminal(handle: String, status: DeskStatus)
    case closeRefusedTerminal(handle: String, status: DeskStatus)
    case workSessionCapReached(scope: String, limit: Int, handle: String)
    case unknownReservation(reservationId: String, handle: String)
    case reservationAlreadyComplete(reservationId: String, handle: String)
    case workReservationNotReady(handle: String)
    case blockedOnUnknown(handle: String, blocker: String)
    case blockedOnSelf(handle: String)
    case blockedOnCycle(handle: String, handles: [String])
    case deferUntilUnparseable(handle: String, value: String)
    case notifyTriggerUnsupported(String)
    case liveActivityMetadataEmpty(field: String)
    case laneOfUnknown(handle: String, laneOf: String)
    case laneOfSelf(handle: String)
    case compactionBaseCorrupt(path: String)
    case compactionBaseUnreadable(path: String)
    case compactionRebuildUnavailable
    case compactionBoundaryUnavailable
    case journalUnavailable(path: String, reason: String)
    case invalidOperation(token: String)

    public static let repairAction = "desk.repair"
    public static let repairInstruction = "Call desk.repair to recover the readable Desk records."
    public static let backupInstruction = "Use a verified iCloud Drive → NativeAgent-Backups snapshot. If it contains snapshot.aar, extract it to a new local folder first. Quit NativeAgent, move the current desk folder aside, copy data/desk into the active data root and reopen NativeAgent."

    public var needsJournalRepair: Bool {
        switch self {
        case .compactionBaseCorrupt, .compactionBaseUnreadable, .journalUnavailable: true
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .unknownHandle(let h):
            return "desk: no item with handle \(h)"
        case .findingArchived(let handle):
            return "desk: this finding already belongs to archived item \(handle); review its history instead of filing it again"
        case let .terminalStatusRefusedNonTerminalChild(handle, childHandle):
            return "desk: cannot close \(handle) — child \(childHandle) is not terminal (done/canceled)"
        case .childRefusedTerminalParent(let parentHandle):
            return "desk: cannot add a child under terminal parent \(parentHandle); reopen the parent first"
        case let .nonTerminalStatusRefusedTerminalAncestor(handle, ancestorHandle):
            return "desk: cannot reopen \(handle) while ancestor \(ancestorHandle) is terminal; reopen the ancestor first"
        case .directArchiveRequiresGuardedPath(let handle):
            return "desk: cannot append archive op directly for \(handle)"
        case .queueCreationRequiresQueuePath:
            return "desk: use queue.add to add a step to my queue so its readiness and origin are preserved"
        case .pursuitCapReached(let open):
            return "desk: cap reached — \(open.count) open self-pursuits already (max \(DeskStore.maxOpenAgentPursuits)): "
                + open.joined(separator: ", ") + "; close or abandon one before opening or reopening another"
        case .pursuitCareCanceled(let handle):
            return "desk: \(handle), a pursuit of this care, was canceled (the user's veto or let go); a canceled care is not taken up again"
        case .pursuitFieldMissing(let reason):
            return "desk: pursuit refused — \(reason)"
        case .pursuitDossierInvalid(let reason):
            return "desk: pursuit evidence refused — \(reason)"
        case .genericPathCannotCreateAgent(let handle):
            return "desk: the generic add-item path cannot create an origin=agent pursuit (\(handle)); use openPursuit"
        case .notAPursuit(let handle):
            return "desk: \(handle) is not a self-pursuit (origin=agent, kind=project)"
        case let .vetoRefusedTerminal(handle, status):
            return "desk: cannot veto \(handle) — it is already terminal (status \(status.rawValue))"
        case let .closeRefusedTerminal(handle, status):
            return "desk: cannot close \(handle) — it is already terminal (status \(status.rawValue)); "
                + "reopen it first if the recorded outcome is wrong"
        case let .workSessionCapReached(scope, limit, handle):
            return "desk: work-session cap reached — \(scope) limit \(limit) for \(handle) already met today"
        case let .unknownReservation(reservationId, handle):
            return "desk: no reservation \(reservationId) on \(handle); reserve the slot before completing it"
        case let .reservationAlreadyComplete(reservationId, handle):
            return "desk: reservation \(reservationId) on \(handle) is already complete; a slot completes once"
        case .workReservationNotReady(let handle):
            return """
                desk: cannot reserve work on \(handle); inspect its pursuit lifetime and resolve its or its ancestor's blockers, user input, or \
                deferral first
                """
        case let .blockedOnUnknown(handle, blocker):
            return "desk: cannot block \(handle) on '\(blocker)' — no live item with that handle; blockers point at ITEMS, not prose"
        case .blockedOnSelf(let handle):
            return "desk: \(handle) cannot block itself"
        case let .blockedOnCycle(handle, handles):
            return "desk: that edge would close a blocked-on cycle through \(handles.joined(separator: " → ")) — \(handle) would wait on itself"
        case let .deferUntilUnparseable(handle, value):
            return "desk: cannot defer \(handle) until '\(value)' — expected a yyyy-MM-dd day or a full ISO timestamp"
        case .notifyTriggerUnsupported(let trigger):
            let names = NotifyPolicy.triggerNames.filter { $0 != NotifyPolicy.explicitTrigger }.joined(separator: ", ")
            return "desk: unsupported notification trigger '\(trigger)'; use \(names), or " +
                "\(NotifyPolicy.explicitTrigger) (alone for a one-time announcement)"
        case .liveActivityMetadataEmpty(let field):
            return "desk: \(field) must be non-empty when supplied"
        case let .laneOfUnknown(handle, laneOf):
            return "desk: cannot link \(handle) to laneOf \(laneOf) — no live item has that handle"
        case .laneOfSelf(let handle):
            return "desk: \(handle) cannot be its own laneOf parent"
        case .compactionBaseCorrupt(let path):
            return "The Desk's compacted state at \(path) could not be decoded. " + Self.repairInstruction
        case .compactionBaseUnreadable(let path):
            return "The Desk's compacted state at \(path) could not be read. " + Self.repairInstruction
        case .compactionRebuildUnavailable:
            return "The Desk's compacted state cannot be read or rebuilt. " + Self.backupInstruction
        case .compactionBoundaryUnavailable:
            return "Desk repair cannot determine which journal records were already folded into the compacted state. " + Self.backupInstruction
        case let .journalUnavailable(path, reason):
            return "The Desk journal at \(path) is unavailable. \(reason) " + Self.repairInstruction
        case .invalidOperation(let token):
            return "desk: \(token) does not encode a complete current operation; no journal row was written. Repair its arguments at the mutation owner."
        }
    }
}
