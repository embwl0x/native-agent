import Foundation
import NativeAgentShared
import Darwin
import PersistenceCore
// Blueprint: | `DeskCompactionBase.swift` | Check the persisted Desk fold base and round trip |

/// Carry state and raw-history ledgers through the compacted prefix so replay can safely use only the tail.
struct DeskCompactionBase: Sendable {
    let state: DeskState
    /// Keep alias high-water across truncation so archived siblings' aliases cannot be reused.
    let aliasHighWater: [String: Int]
    let lastNonTerminal: [String: DeskNonTerminalRecord]
    let lastCompactedOpId: String
    let compactedAt: String
    let compactedOpCount: Int

    func toJSON() -> JSONValue {
        .object([
            "version": .int(1),
            "state": state.toJSON(),
            "aliasHighWater": .object(aliasHighWater.mapValues { .int(Int64($0)) }),
            "lastNonTerminal": .object(lastNonTerminal.mapValues { $0.toJSON() }),
            "lastCompactedOpId": .string(lastCompactedOpId),
            "compactedAt": .string(compactedAt),
            "compactedOpCount": .int(Int64(compactedOpCount)),
        ])
    }

    /// Compaction-base decode requires every row and ledger key; the tail cannot replace missing data.
    static func fromJSON(_ value: JSONValue) -> DeskCompactionBase? {
        guard case .object(let obj) = value,
              case .int(1)? = obj["version"],
              let stateVal = obj["state"], let state = DeskState.fromJSON(stateVal),
              // The sole snapshot must preserve every stored value.
              deskBaseRoundTripIsFaithful(decoded: state, onDisk: stateVal),
              case .string(let lastCompactedOpId)? = obj["lastCompactedOpId"],
              !lastCompactedOpId.isEmpty,
              case .string(let compactedAt)? = obj["compactedAt"],
              case .object(let hw)? = obj["aliasHighWater"],
              case .object(let lnt)? = obj["lastNonTerminal"],
              case .int(let rawCount)? = obj["compactedOpCount"], rawCount >= 0,
              let compactedOpCount = Int(exactly: rawCount) else { return nil }
        var aliasHighWater: [String: Int] = [:]
        for (k, v) in hw {
            guard case .int(let i) = v else { return nil }
            aliasHighWater[k] = Int(i)
        }
        var lastNonTerminal: [String: DeskNonTerminalRecord] = [:]
        for (k, v) in lnt {
            guard let rec = DeskNonTerminalRecord.fromJSON(v) else { return nil }
            lastNonTerminal[k] = rec
        }
        return DeskCompactionBase(
            state: state,
            aliasHighWater: aliasHighWater,
            lastNonTerminal: lastNonTerminal,
            lastCompactedOpId: lastCompactedOpId,
            compactedAt: compactedAt,
            compactedOpCount: compactedOpCount
        )
    }
}

/// Preserve exact accounting; synthesized ledgers or clamped bounds would change saved state.
func deskBaseRoundTripIsFaithful(decoded state: DeskState, onDisk: JSONValue) -> Bool {
    state.toJSON() == onDisk
}
