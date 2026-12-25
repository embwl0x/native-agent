import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AbilityStore+StateRepair.swift` | Check, preserve and restore ability accounting without changing ability authority |

package struct AbilityStateRepair: DoorAnswer {
    package let detail: String
    package var expectedDigest: String?
    package var damaged: [String]?
    package var readableState: [String: JSONValue]?
    package var preserved: String?
    package var setAside: [String]?

    package init(detail: String, expectedDigest: String? = nil, damaged: [String]? = nil, readableState: [String: JSONValue]? = nil,
                 preserved: String? = nil, setAside: [String]? = nil) {
        (self.detail, self.expectedDigest, self.damaged) = (detail, expectedDigest, damaged)
        (self.readableState, self.preserved, self.setAside) = (readableState, preserved, setAside)
    }
}

extension AbilityStore {
    func stateRepairFailure(_ error: Error) -> ToolFailureError {
        let words = "Ability run state is unavailable: \(error.localizedDescription). Call abilities.restore_state without arguments to inspect it."
        return ToolFailureError(words, effects: .none, owner: Self.runsPath,
            nextCall: ToolFailureError.call("app", ["action": .string("abilities.restore_state")]), instruction: words)
    }

    package func inspectStateForRepair() throws -> JSONValue {
        try Self.withLock {
            guard try runRows.stands() else {
                return try AbilityStateRepair(detail: "There is no saved ability run state.").answer(status: "ok", ["effects": .string("none")])
            }
            let bytes: Data
            do { bytes = try Self.checkedBytes(runsURL).0 }
            catch {
                throw ToolFailureError("The ability state bytes could not be checked. Restore access to the saved state. \(error.localizedDescription)",
                    effects: .none, owner: runsURL.path, status: .refused)
            }
            let records = try recoverableAccounting()
            if records.damaged.isEmpty {
                return try AbilityStateRepair(detail: "Saved ability state reads cleanly.").answer(status: "ok", ["effects": .string("none")])
            }
            return try AbilityStateRepair(
                detail: "Keep the readable rows unchanged. Use authoritative run evidence to recover damaged rows before restoring.",
                expectedDigest: SHA256Hex.of(bytes), damaged: records.damaged, readableState: records.readable).answer(status: "ok", ["effects": .string("none")])
        }
    }

    public func restoreState(_ state: JSONValue, expectedDigest: String, turn: Turn?) throws -> URL {
        try restoreStateWithReceipt(state, expectedDigest: expectedDigest, turn: turn).archive
    }

    package func restoreStateWithReceipt(_ state: JSONValue, expectedDigest: String, turn: Turn?) throws -> (archive: URL, rejected: [String]) {
        try Self.withLock {
            try CapabilityLifecycle.requireWrite(turn: turn)
            _ = try runRows.stands()
            let original = try Self.checkedBytes(runsURL).0
            guard SHA256Hex.of(original) == expectedDigest else {
                throw stateRepairFailure(Self.failure("Saved ability state changed since inspection."))
            }
            let records = try recoverableAccounting()
            if records.damaged.isEmpty {
                throw ToolFailureError("Ability run state is readable; nothing was restored.", argumentPath: "state", effects: .none)
            }
            try state.validate(schema: Self.recoveryStateSchema)
            var restored: [String: JSONValue] = [:]
            do { for (id, row) in state.objectValue ?? [:] { restored[id] = try Self.runRow(id: id, row.serialize(pretty: false)) } }
            catch { throw ToolFailureError("state must contain recovered accounting rows, including pending work.", argumentPath: "state", effects: .none) }
            for (id, row) in records.readable where restored[id] != row {
                throw ToolFailureError("Preserve readable accounting rows unchanged; only repair damaged rows.", argumentPath: "state.\(id)",
                    effects: .none)
            }
            for (id, value) in restored {
                _ = try path(id: id)
                guard let row = value.objectValue, Set(row.keys).isSubset(of: Self.statistics) else {
                    throw ToolFailureError("Restore only accounting fields; authority remains in each ability file.", argumentPath: "state.\(id)",
                        effects: .none)
                }
            }
            let archive = try DurableFiles.preserveDamagedFile(at: runsURL)
            try saveRunRows(restored, removing: records.damaged)
            folder.moved(Self.stateFile)
            guard try readState() == restored else { throw Self.failure("Restored ability state did not read back; the damaged bytes remain preserved.") }
            Self.DidChange(path: root.path).post()
            return (archive, records.damaged)
        }
    }

    private func recoverableAccounting() throws -> (readable: [String: JSONValue], damaged: [String]) {
        guard let rows = try? runRowTexts() else { throw Self.uncheckableRows() }
        let readable = rows.reduce(into: [String: JSONValue]()) { $0[$1.key] = try? Self.runRow(id: $1.key, $1.value) }
        return (readable, rows.keys.filter { readable[$0] == nil }.sorted())
    }
}
