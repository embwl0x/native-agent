import Foundation
import SenseCore
import NativeAgentCore
import PersistenceCore
// Blueprint: | `EngineCarriedHabits.swift` | Join terminal and dispatch evidence off-turn to record carried-work trials from the agent's thoughts |

enum EngineCarriedHabits {
    static func record(turn: String, dataRoot: URL) async {
        // Terminal persistence can overtake trace ingress; this background observer waits for accepted rows without holding the turn.
        await TurnTraceBus.shared.drainForProcessExit()
        do {
            let read = try await TurnTracePersistLane(dataRootOverride: dataRoot).events(.init(subjects: [turn], kinds: [
                "turn.accepted", "turn.terminal", "turn.cancelled", "turn.failed", "work.identified", "tool.dispatch", "tool.dispatch.closed", "llm.call",
            ]))
            let events = read.events
            guard read.isClean,
                  events.contains(where: { $0.kind == "turn.accepted" && $0.sessionId == Attention.stream }),
                  // Only a turn that finished teaches how a step is handled; a failed or cancelled attempt is a miss, not a way.
                  let terminal = events.last(where: { TurnTraceEvent.isTerminalKind($0.kind) }), terminal.kind == "turn.terminal",
                  let work = events.first(where: { $0.kind == "work.identified" })?.payload.objectValue?["workIdentity"]?.stringValue,
                  work.hasPrefix("carry.") else { return }
            guard let handling = handling(events) else { return }
            await CarriedHabits.shared.record(handle: String(work.dropFirst(6)), turn: turn, handling: handling,
                modelCalls: events.filter { $0.kind == "llm.call" }.count, at: terminal.ts, dataRoot: dataRoot)
        } catch { nativeLog("carried turn %@ could not be read: %@", turn, error.localizedDescription) }
    }

    private static func handling(_ events: [TurnTraceEvent]) -> [String]? {
        let dispatches = events.filter { $0.kind == "tool.dispatch" }
        let closed = events.filter { $0.kind == "tool.dispatch.closed" }
        let marks = (dispatches + closed).compactMap { $0.payload.objectValue?["dispatchCoverage"]?.objectValue }
        let lives = Set(marks.compactMap { $0["life"]?.stringValue })
        let ordered = dispatches.compactMap { event -> (Int64, [String: JSONValue])? in
            guard let fields = event.payload.objectValue, let ordinal = fields["dispatchCoverage"]?.objectValue?["ordinal"]?.integerValue else { return nil }
            return (ordinal, fields)
        }.sorted { $0.0 < $1.0 }
        guard closed.count == 1, lives.count == 1, marks.count == dispatches.count + 1,
              let total = closed.first?.payload.objectValue?["dispatchCoverage"]?.objectValue?["ordinal"]?.integerValue,
              total == Int64(exactly: dispatches.count), ordered.count == dispatches.count,
              ordered.enumerated().allSatisfy({ $0.element.0 == Int64(exactly: $0.offset) }) else { return nil }
        var began: Set<String> = [], ended: Set<String> = []
        var wrappers: Set<String> = [], withChildren: Set<String> = []
        var actions: [String] = []
        var bindable = true
        for (_, fields) in ordered {
            guard fields["automaticOrigin"] == nil else { continue }
            let parent = fields["parentId"]?.stringValue
            if let parent, !wrappers.contains(parent) { continue }
            guard let receipt = fields["receipt"]?.objectValue, let id = receipt["id"]?.stringValue else { return nil }
            if fields["phase"] == .string("begin") {
                guard began.insert(id).inserted else { return nil }
                if let parent { withChildren.insert(parent) }
                guard let action = receipt["action"]?.trimmedString else { bindable = false; continue }
                if action == "app" {
                    let keys = fields["argKeys"]?.arrayValue
                    if parent == nil, keys?.contains(.string("actions")) == true || keys?.contains(.string("script")) == true {
                        wrappers.insert(id)
                    } else { bindable = false }
                } else { actions.append(action) }
            } else if fields["phase"] == .string("end") {
                guard began.contains(id), ended.insert(id).inserted else { return nil }
                let result = receipt["resultReceipt"]?.objectValue
                if receipt["status"] != .string("ok") || receipt["resultClass"] != .string("succeeded")
                    || receipt["preview"] != .bool(false) || result?["_truncated"] == .bool(true)
                    || result?["status"] == .string("partial") || result?["effects"] == .string("partial")
                    || result?["effects"] == .string("unknown") || (wrappers.contains(id) && result?["status"] != .string("ok")) {
                    bindable = false
                }
            } else { return nil }
        }
        guard began == ended else { return nil }
        return bindable && wrappers == withChildren ? actions : []
    }
}
