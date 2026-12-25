import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
import SenseCore
// Blueprint: | `Parts+PuttingAway.swift` | The abilities that have not run for a month, with when they last ran, and the one act that puts the chosen ones away, each with the call that brings it back |

extension Parts {
    func unused(at now: Date) throws -> JSONValue? {
        let rows = try abilities.checkedToolRecords().compactMap { tool in tool.unused(at: now).map { (tool: tool, idle: $0) } }
            .sorted { ($0.idle.since, $0.tool.id) < ($1.idle.since, $1.tool.id) }
        guard !rows.isEmpty else { return nil }
        return .object([
            "count": .int(Int64(rows.count)),
            "abilities": .array(rows.map { row in
                .object(["id": .string(row.tool.id), "name": .string(row.tool.name),
                    "last_run_at": row.idle.ran.map { .string(NativeTimestampFormat.plainZulu($0)) } ?? .null,
                    "since": .string(NativeTimestampFormat.plainZulu(row.idle.since))])
            }),
            "note": .string("These have not run for a month. Which of them to put away is yours to decide; none goes by itself. "
                + "ability.disable {ids:[…]} puts the chosen ones away in one act, and each comes back with the call its receipt gives."),
        ])
    }

    func disable(all named: [String], reason: String?, steer: [String], fullMac: Bool, turn: Turn?) async -> Outcome {
        var rows: [JSONValue] = [], away: [String] = [], left: [(said: String, fields: [String: JSONValue])] = [], seen: Set<String> = []
        var effects: [ToolFailureError.Effects] = []
        for name in named where seen.insert(name.lowercased()).inserted {
            if let row = try? self.row(name), Self.string(row, "candidateDigest") != nil, let id = Self.string(row, "id") {
                let why = "\(Self.string(row, "name") ?? id) has a version waiting; keep it with ability.enable or drop it with ability.drop pending:true first."
                left.append((why, ["reason": .string("version_waiting")]))
                effects.append(.none)
                rows.append(.object(["id": .string(id), "status": .string("failed"), "detail": .string(why), "reason": .string("version_waiting")]))
                continue
            }
            let one = await disable(name, reason: reason, steer: steer, fullMac: fullMac, ownerAuthorized: false, turn: turn)
            let id = one.fields["id"]?.stringValue ?? name
            var row: [String: JSONValue] = ["id": .string(id), "status": .string(one.ok ? "off" : "failed"), "detail": .string(one.text)]
            if one.ok {
                away.append(one.fields["name"]?.stringValue ?? id)
                effects.append(one.fields["changed"] == .bool(false) ? .none : .occurred)
                if let kept = try? self.row(id) {
                    var args: [String: JSONValue] = ["id": .string(id)]
                    if let version = Self.string(kept, "codeFingerprint") { args["version"] = .string(version) }
                    row["bring_back"] = .object(["action": .string("ability.enable"), "args": .object(args)])
                }
            } else {
                left.append((one.text, one.fields))
                effects.append(one.fields["effects"]?.stringValue.map(ToolFailureError.Effects.init(reported:)) ?? ToolFailureError.Effects.none)
                row["reason"] = one.fields["reason"]
            }
            rows.append(.object(row))
        }
        var fields: [String: JSONValue] = ["abilities": .array(rows)]
        let effect = ToolFailureError.Effects.merge(effects) ?? ToolFailureError.Effects.none
        fields["effects"] = .string((!left.isEmpty && effect == .occurred ? ToolFailureError.Effects.partial : effect).rawValue)
        guard let first = left.first else {
            return (true, away.joined(separator: ", ") + (away.count == 1 ? " is" : " are") + " off; each row's bring_back turns it on again.", fields)
        }
        fields["reason"] = first.fields["reason"] ?? .string("ability_disable_failed")
        fields["remedy"] = first.fields["remedy"]
        return (false, (away.isEmpty ? "" : away.joined(separator: ", ") + (away.count == 1 ? " is" : " are") + " off. ")
            + "Not put away: " + left.map(\.said).joined(separator: " "), fields)
    }
}
