import Foundation
import DeskCore
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `EngineCarriedHabits.swift` | Join terminal and dispatch evidence off-turn to record carried-work trials from the agent's thoughts |

enum EngineCarriedHabits {
    static func record(on row: TurnTracePersistLane.PersistedRow, dataRoot: URL) async {
        guard row.sessionID == Attention.stream else { return }
        let turn = row.turnID
        let lane = TurnTracePersistLane(dataRootOverride: dataRoot)
        do {
            guard try await lane.isSecondCompletion(row) else { return }
            let identity = try await lane.events(.init(subjects: [turn], kinds: ["work.identified"]))
            guard identity.isClean, identity.events.count == 1,
                  let source = identity.events.first, source.turnId == turn, source.sessionId == Attention.stream,
                  let work = source.payload.objectValue?["workIdentity"]?.stringValue,
                  work.hasPrefix("carry.") else { return }
            try await TurnTraceBus.shared.flush(turnId: turn)
            let read = try await lane.events(.init(subjects: [turn], kinds: Array(TurnTraceEvent.terminalKinds) + [
                "turn.accepted", "tool.dispatch", "tool.dispatch.closed", "llm.call",
            ]))
            let events = read.events
            let terminals = events.filter { TurnTraceEvent.isTerminalKind($0.kind) }
            guard read.isClean, terminals.count == 1,
                  events.contains(where: { $0.kind == "turn.accepted" && $0.sessionId == Attention.stream }),
                  let terminal = terminals.first, terminal.terminalState == .completed,
                  terminal.payload.objectValue?["failedToolSlotCount"]?.integerValue == 0,
                  let handling = handling(events) else { return }
            await CarriedHabits.shared.record(handle: String(work.dropFirst(6)), turn: turn, handling: handling.actions, inputs: handling.inputs,
                modelCalls: events.filter { $0.kind == "llm.call" && !["memory_interpret", "memory_held"].contains($0.payload.objectValue?["purpose"]?.stringValue ?? "") }.count,
                at: terminal.ts, dataRoot: dataRoot)
        } catch { nativeLog("carried turn %@ could not be read: %@", turn, error.localizedDescription) }
    }

    private static func handling(_ events: [TurnTraceEvent]) -> (actions: [String], inputs: [String]?)? {
        guard let ordered = TurnTracePersistLane.coveredDispatches(events) else { return nil }
        typealias Deed = TurnTracePersistLane.Deed
        var began: [Deed.Key: Deed] = [:], ended = Set<Deed.Key>()
        var wrappers = Set<Deed.Key>(), withChildren = Set<Deed.Key>()
        var actions: [String] = [], inputs: [String]? = []
        var bindable = true
        for (_, event) in ordered {
            guard let fields = event.payload.objectValue, fields["automaticOrigin"] == nil else { continue }
            guard let deed = Deed(turn: event.turnId, fields: fields) else { return nil }
            guard deed.included(in: wrappers) else { continue }
            if fields["phase"] == .string("begin") {
                guard began.updateValue(deed, forKey: deed.key) == nil else { return nil }
                if let parent = deed.parent { withChildren.insert(parent) }
                if deed.wrapper {
                    wrappers.insert(deed.key)
                } else if deed.action == "app" {
                    bindable = false
                } else {
                    actions.append(deed.action)
                    guard inputs != nil, actions.count <= CarriedHabits.handlingLimit else { continue }
                    let tool = fields["name"]?.stringValue ?? ""
                    let digest = (fields["args"]?.stringValue).flatMap { try? JSONValue.parse(Data($0.utf8)).objectValue }.flatMap { said in
                        let call = ToolNameAliases.doorCall(tool, said)
                        return try? CarriedHabits.argumentsDigest(tool == "app" ? call["args"] ?? .object([:]) : .object(call.filter { !$0.key.hasPrefix("__") }))
                    }
                    if let digest { inputs?.append(digest) } else { inputs = nil }
                }
            } else if fields["phase"] == .string("end") {
                guard let opening = began[deed.key], ended.insert(deed.key).inserted,
                      opening.parent == deed.parent, opening.action == deed.action, opening.wrapper == deed.wrapper else { return nil }
                if !deed.succeeded { bindable = false }
            } else { return nil }
        }
        guard began.count == ended.count else { return nil }
        return bindable && wrappers == withChildren ? (actions, inputs) : ([], [])
    }
}
