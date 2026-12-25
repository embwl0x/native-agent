import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnProgram+MetAct.swift` | What the turn's log says of what met a round's calls before they ran: the memory, the facts about their files, and which calls those held, if any |

extension TurnProgram {
    struct MetAct {
        var memory: String?
        var facts: [String] = []
        var calls: [Int]
        var words: String

        var saved: JSONValue {
            var row: [String: JSONValue] = ["words": .string(words), "calls": .array(calls.map { .int(Int64($0)) })]
            row["memory"] = memory.map(JSONValue.string)
            if !facts.isEmpty { row["facts"] = .array(facts.map(JSONValue.string)) }
            return .object(row)
        }

        static func holds(_ met: JSONValue?, call: Int) -> Bool {
            met?.objectValue?["calls"]?.arrayValue?.contains(.int(Int64(call))) ?? true
        }
    }

    static func callDigest(name: String, input: [String: JSONValue]) -> String? {
        try? JSONValue.object(["name": .string(name), "input": .object(input)]).serializedSHA256()
    }

    private static func callDigests(_ event: JSONValue?, heldBy met: JSONValue? = nil) -> Set<String> {
        Set((event?.objectValue?["calls"]?.arrayValue ?? []).enumerated().compactMap { at, call in
            guard MetAct.holds(met, call: at), let name = call.objectValue?["name"]?.stringValue else { return nil }
            return callDigest(name: name, input: call.objectValue?["input"]?.objectValue ?? [:])
        })
    }

    var metActs: [(memory: String?, facts: [String], calls: Set<String>)] {
        log.compactMap { row in
            guard let entry = row.objectValue, let met = entry["met"]?.objectValue else { return nil }
            return (met["memory"]?.stringValue, JSONValue.stringArray(met["facts"]), Self.callDigests(entry["event"], heldBy: entry["met"]))
        }
    }
}
