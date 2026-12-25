import Foundation
import NativeAgentShared
import Darwin
import PersistenceCore
// Blueprint: | `DeskCompactionBase.swift` | Check the persisted Desk fold base and round trip |

struct DeskCompactionBase: Sendable {
    struct Writer: Sendable {
        let turn: String?
    }

    let writers: [String: Writer]
    let state: DeskState
    let aliasHighWater: [String: Int]
    let lastNonTerminal: [String: DeskNonTerminalRecord]
    let lastCompactedOpId: String
    let compactedAt: String
    let compactedOpCount: Int

    func toJSON() -> JSONValue {
        .object([
            "version": .int(1),
            "state": state.toJSON(),
            "writers": .object(writers.mapValues { $0.turn.map(JSONValue.string) ?? .null }),
            "aliasHighWater": .object(aliasHighWater.mapValues { .int(Int64($0)) }),
            "lastNonTerminal": .object(lastNonTerminal.mapValues { $0.toJSON() }),
            "lastCompactedOpId": .string(lastCompactedOpId),
            "compactedAt": .string(compactedAt),
            "compactedOpCount": .int(Int64(compactedOpCount)),
        ])
    }

    static func fromJSON(_ value: JSONValue) -> DeskCompactionBase? {
        guard case .object(let obj) = value,
              case .int(1)? = obj["version"],
              let stateVal = obj["state"], let state = DeskState.fromJSON(stateVal),
              deskBaseRoundTripIsFaithful(decoded: state, onDisk: stateVal),
              DeskClock.parseISO(state.generatedTs) != nil, state.items.allSatisfy({ DeskStore.isNumber($0.alias) }),
              case .string(let lastCompactedOpId)? = obj["lastCompactedOpId"],
              !lastCompactedOpId.isEmpty,
              case .string(let compactedAt)? = obj["compactedAt"],
              case .object(let hw)? = obj["aliasHighWater"],
              case .object(let lnt)? = obj["lastNonTerminal"],
              case .int(let rawCount)? = obj["compactedOpCount"], rawCount >= 0,
              let compactedOpCount = Int(exactly: rawCount) else { return nil }
        var aliasHighWater: [String: Int] = [:]
        for (k, v) in hw {
            guard case .int(let i) = v, i >= 0, i < Int64.max else { return nil }
            aliasHighWater[k] = Int(i)
        }
        var lastNonTerminal: [String: DeskNonTerminalRecord] = [:]
        for (k, v) in lnt {
            guard let rec = DeskNonTerminalRecord.fromJSON(v) else { return nil }
            lastNonTerminal[k] = rec
        }
        var writers: [String: Writer] = [:]
        if let saved = obj["writers"] {
            guard case .object(let rows) = saved else { return nil }
            let handles = Set(state.items.map(\.handle))
            for (handle, value) in rows {
                guard handles.contains(handle) else { return nil }
                switch value {
                case .string(let turn): writers[handle] = Writer(turn: turn)
                case .null: writers[handle] = Writer(turn: nil)
                default: return nil
                }
            }
        }
        return DeskCompactionBase(
            writers: writers,
            state: state,
            aliasHighWater: aliasHighWater,
            lastNonTerminal: lastNonTerminal,
            lastCompactedOpId: lastCompactedOpId,
            compactedAt: compactedAt,
            compactedOpCount: compactedOpCount
        )
    }
}

func deskBaseRoundTripIsFaithful(decoded state: DeskState, onDisk: JSONValue) -> Bool {
    state.toJSON() == DeskAim.reworded(onDisk)
}
