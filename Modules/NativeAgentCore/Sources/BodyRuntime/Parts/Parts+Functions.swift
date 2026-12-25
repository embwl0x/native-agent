import Foundation
import NativeAgentCore
import PersistenceCore
import SenseCore
// Blueprint: | `Parts+Functions.swift` | Exact shipped and authored functions and the observations of each turn revision that changed one |

extension Parts {
    private func functions(_ source: String) async throws -> [String: String] {
        guard !source.isEmpty else { return [:] }
        let analysis = try await OwnedProgramRunner(dataRoot: root).analyze(source)
        return analysis.functions.mapValues { span in
            (source as NSString).substring(with: NSRange(location: span[0], length: span[1] - span[0]))
        }
    }

    func changedFunctions(from before: String, to after: String) async throws -> JSONValue {
        let old = try await functions(OwnTurn.split(before).own ?? "")
        let new = try await functions(OwnTurn.split(after).own ?? "")
        let changed = Set(old.keys).union(new.keys).filter { name in
            guard let before = old[name], let after = new[name] else { return true }
            return !before.utf8.elementsEqual(after.utf8)
        }
        return .array(changed.sorted().map(JSONValue.string))
    }

    func functionReading(id: String, kind: String, source: String, version: String, name: String, body: String?,
                         observations: JSONValue?) async throws -> JSONValue {
        guard !name.isEmpty, body == nil || body == "own" || body == "shipped" else {
            throw PartError.invalid("Choose a function name and optionally body own or shipped.")
        }
        var selected: [String: JSONValue] = ["name": .string(name), "version": .string(version)]
        if body != "shipped" {
            let own = id == Self.turnID ? OwnTurn.split(source).own ?? "" : source
            selected["own"] = own.isEmpty ? .null : try await AbilityStore.function(name, in: own, dataRoot: root).map(JSONValue.string) ?? .null
        }
        if body != "own" {
            selected["shipped"] = try await AbilityStore.seedFunction(name, of: id, dataRoot: root).map(JSONValue.string) ?? .null
        }
        var result: [String: JSONValue] = ["status": .string("ok"), "id": .string(id), "kind": .string(kind),
            "name": .string(id), "function": .object(selected)]
        result["observations"] = observations
        return .object(result)
    }

    func observations(_ state: JSONValue?, function: String?) throws -> JSONValue {
        let row = state?.objectValue
        let history = row?["trials"]?.arrayValue ?? []
        let trials = history + [row?["trial"] ?? .null]
        let readings: [JSONValue] = try trials.compactMap { value in
            guard var trial = value.objectValue, let key = trial["measure"]?.stringValue,
                  let id = trial["trial_id"]?.stringValue else { return nil }
            trial["kept_turns"] = nil
            if let function {
                guard trial["functions"]?.arrayValue?.contains(.string(function)) == true else { return nil }
            }
            if function != nil || trial["functions"] == .array([]) {
                let writes = try AttentionNotebook.changes(dataRoot: root, trial: id).filter { $0.objectValue?["key"] == .string(key) }
                trial["changes"] = .array(writes.filter { $0.objectValue?["writer"] == .string(id) })
                let others = writes.filter { $0.objectValue?["writer"] != .string(id) }
                if !others.isEmpty { trial["other_writes"] = .array(others) }
                if trial["closed"] == nil { trial["now"] = try AttentionNotebook.read(dataRoot: root)[key] ?? .null }
            } else {
                trial = trial.filter { ["trial_id", "measure", "functions", "verdict", "predecessor"].contains($0.key) }
            }
            return .object(trial)
        }
        return .array(readings)
    }
}
