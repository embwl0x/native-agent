import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AbilityStore+StateRepair.swift` | Check, preserve and restore ability accounting without changing ability authority |

extension AbilityStore {
    func stateRepairFailure(_ error: Error) -> ToolFailureError {
        let words = "Ability run state is unavailable: \(error.localizedDescription). Call abilities.restore_state without arguments to inspect it."
        return ToolFailureError(words, effects: .none, owner: "abilities/state.json",
            nextCall: ToolFailureError.call("app", ["action": .string("abilities.restore_state")]), instruction: words)
    }

    package func inspectStateForRepair() throws -> JSONValue {
        try Self.withLock {
            let url = root.appendingPathComponent("state.json")
            let bytes: Data
            do {
                try Self.checkPath(url)
                guard try Self.fileRevision(url) != "missing" else {
                    return .object(["status": .string("ok"), "effects": .string("none"),
                        "detail": .string("There is no saved ability run state.")])
                }
                bytes = try Self.checkedBytes(url).0
            } catch {
                throw ToolFailureError("The ability state bytes could not be checked. Restore access to the saved state. \(error.localizedDescription)",
                    effects: .none, owner: url.path, status: .refused)
            }
            if (try? Self.decodeState(bytes)) != nil {
                return .object(["status": .string("ok"), "effects": .string("none"), "detail": .string("Saved ability state reads cleanly.")])
            }
            let records = try Self.recoverableAccounting(bytes)
            return .object(["status": .string("ok"), "effects": .string("none"), "expected_digest": .string(SHA256Hex.of(bytes)),
                "readable_state": .object(records.readable), "damaged": .array(records.damaged.map(JSONValue.string)),
                "detail": .string("Keep the readable rows unchanged. Use authoritative run evidence to recover damaged rows before restoring.")])
        }
    }

    public func restoreState(_ state: JSONValue, expectedDigest: String, turn: Turn?) throws -> URL {
        try restoreStateWithReceipt(state, expectedDigest: expectedDigest, turn: turn).archive
    }

    package func restoreStateWithReceipt(_ state: JSONValue, expectedDigest: String, turn: Turn?) throws -> (archive: URL, rejected: [String]) {
        try Self.withLock {
            try CapabilityLifecycle.requireWrite(turn: turn)
            let url = root.appendingPathComponent("state.json")
            try Self.checkPath(url)
            let original = try Self.checkedBytes(url).0
            guard SHA256Hex.of(original) == expectedDigest else {
                throw stateRepairFailure(Self.failure("Saved ability state changed since inspection."))
            }
            if (try? Self.decodeState(original)) != nil {
                throw ToolFailureError("Ability run state is readable; nothing was restored.", argumentPath: "state", effects: .none)
            }
            let records = try Self.recoverableAccounting(original)
            try state.validate(schema: Self.recoveryStateSchema)
            let bytes = try state.serializedData(pretty: true)
            let restored: [String: JSONValue]
            do { restored = try Self.decodeState(bytes) }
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
            let archive = try DurableFiles.preserveDamagedFile(at: url)
            try DurableFiles.writeDataAtomicDurable(bytes, to: url)
            guard try readState() == restored else { throw Self.failure("Restored ability state did not read back; the damaged bytes remain preserved.") }
            Self.DidChange(path: root.path).post()
            return (archive, records.damaged)
        }
    }

    private static func recoverableAccounting(_ bytes: Data) throws -> (readable: [String: JSONValue], damaged: [String]) {
        guard let rows = (try? JSONValue.parse(bytes))?.objectValue else {
            throw ToolFailureError("The saved ability state has no checkable row boundaries. Restoring now could erase readable accounting and pending work. The saved bytes were kept in place.",
                effects: .none, owner: "abilities/state.json", status: .refused)
        }
        let readable = rows.filter { (try? validateCounterRow(id: $0.key, value: $0.value)) != nil }
        return (readable, rows.keys.filter { readable[$0] == nil }.sorted())
    }
}
