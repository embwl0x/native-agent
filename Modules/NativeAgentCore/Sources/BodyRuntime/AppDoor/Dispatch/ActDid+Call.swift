import DeskCore
import MacNerves
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ActDid+Call.swift` | What a call does, known from its binding before it runs, and what it did once its receipt is in: the receipt may only narrow it, and what nobody knows is left unsaid. `ActSaid` is both answers, made once at completion and written on the result, the receipt and the act's account |

struct ActSaid: Sendable {
    let did: ActDid?
    let came: ActCame

    init(_ asked: ActDid?, result: JSONValue) {
        let reply = ToolResult(result)
        if asked == .sent, let fields = result.objectValue, !reply.said("preview"),
           !ChatToolOutcome.isWaitingOnPerson(result), !ChatToolOutcome.permissionCardIsUp(result),
           AgentMessageStanding.keptHere(fields["result"]?.objectValue ?? fields) {
            did = .kept
            self.came = ActCame(.notDone, "I kept it here. Not sent yet.")
            return
        }
        let came = ActCame(reply, looking: asked == .looked)
        did = ActDid.settled(asked, came: came, reply: reply)
        let still = did == nil && came == ActCame(.done) && [.kept, .sent, .changed].contains(asked)
        self.came = still ? ActCame(.done, "Nothing changed.") : came
    }

    func write(on fields: inout [String: JSONValue]) {
        if let did { fields[ActDid.key] = .string(did.rawValue) } else if fields[ActDid.key]?.stringValue != nil { fields[ActDid.key] = nil }
        fields[ActCame.key] = came.json
    }
}

extension ActDid {
    static func asked(_ tool: String, input: [String: JSONValue], ability: String?, binding: AppActionBinding?) -> ActDid? {
        if tool == "app" {
            if input["script"]?.trimmedString != nil || (input["actions"] ?? .null) != .null { return .ran }
            if (input["action"] ?? .null) == .null { return input["__undo_receipt"] == nil ? .looked : .changed }
        }
        guard let binding else { return nil }
        let args = input["args"]?.objectValue ?? input
        if binding.readOnly(args: args) || AuthoredToolEffects.shellReadOnly(binding.tool, input: args) { return .looked }
        if (binding.descriptor?.schema.toolClass ?? binding.toolClass) == .send { return .sent }
        let authored = ability.map { !AppActionBinding.bindsTool($0) } == true
        if authored || (binding.descriptor?.schema.capabilities ?? binding.capabilities).contains(.shell) { return .ran }
        return binding.isOwnKeeping ? .kept : ability == nil ? .changed : .ran
    }

    static func settled(_ asked: ActDid?, came: ActCame, reply: ToolResult) -> ActDid? {
        let result = reply.payload, landed = reply.effects == .occurred || reply.effects == .partial
        guard case .object(let fields) = result else { return came.to == .done ? asked : nil }
        if reply.said("preview") || fields["execution"] == .string("preview") { return .looked }
        guard !ChatToolOutcome.neverRan(result), !ChatToolOutcome.isWaitingOnPerson(result), !ChatToolOutcome.permissionCardIsUp(result) else { return nil }
        switch asked {
        case .ran?: return program(fields, came: came)
        case nil: return ActDid(in: fields)
        case .looked?, .kept?, .sent?, .changed?: break
        }
        if asked == .looked || fields["read_only"] == .bool(true) { return landed ? .changed : came.to == .done ? .looked : nil }
        guard landed || came.to == .done, reply.effects != ToolFailureError.Effects.none, fields["changed"] != .bool(false),
              !reply.said("no_change"), !reply.said("unchanged") else { return nil }
        return asked
    }

    private static func program(_ fields: [String: JSONValue], came: ActCame) -> ActDid? {
        let run = [fields, fields["result"]?.objectValue ?? [:]]
        guard run.contains(where: { $0["calls"] != nil || $0["receipts"] != nil }) else { return .ran }
        let steps = Set(Self.steps(in: fields).map { step -> ActDid in ActDid(in: step) ?? (ActCame(in: step)?.to == .unknown ? .ran : .looked) })
        if steps.isEmpty, came.to != .done { return nil }
        let kept = steps.contains(.kept) || run.contains { $0["notebook_changed"] == .bool(true) }
        return steps.isSubset(of: [.looked, .kept]) ? kept ? .kept : .looked : .ran
    }
}
