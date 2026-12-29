import DeskCore
import SenseCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `MemoryManagerAct+Reading.swift` | Completed acts from dispatch receipts, with unreadable evidence reported by turn or held for proof |

extension MemoryManagerAct {
    static func completedActs(_ turn: CognitiveMomentTurn, dataRoot: URL) async throws -> [MemoryManagerAct] {
        guard let id = turn.turnId, !id.isEmpty else {
            throw ToolFailureError("The recorded turn has no id for its act evidence; repair its input.", effects: .none)
        }
        return try await acts(of: id, session: turn.sessionId, surface: turn.surface, dataRoot: dataRoot)
    }

    package static func acts(of id: String, session: String, surface: String, dataRoot: URL) async throws -> [MemoryManagerAct] {
        try await acts(matching: .init(subjects: [id], kinds: ["tool.dispatch"]), excluding: nil, dataRoot: dataRoot,
                       reporting: (id, session, surface))
    }

    static func acts(matching query: ExperienceStore.DetailQuery, excluding turn: String?, dataRoot: URL,
                     reporting: (String, String, String)? = nil) async throws -> [MemoryManagerAct] {
        let read = try await TurnTracePersistLane(dataRootOverride: dataRoot).events(query)
        var acts: [MemoryManagerAct] = []
        var seen: Set<String> = []
        var unreadable = read.unreadable
        for event in read.events where event.turnId != turn {
            guard let payload = event.payload.objectValue, payload["phase"] == .string("end"),
                  payload["status"] == .string("ok"), let receipt = payload["receipt"]?.objectValue,
                  receipt["resultClass"] == .string("succeeded"), receipt["preview"] == .bool(false) else { continue }
            guard let actID = receipt["id"]?.nonblankString, let action = receipt["action"]?.nonblankString,
                  var account = event.actAccount?.objectValue, account["id"] == .string(actID),
                  account["action"] == .string(action), account["outcome"] != nil else {
                unreadable += 1
                continue
            }
            guard seen.insert(actID).inserted else { continue }
            account["within"] = payload["parentId"]
            acts.append(MemoryManagerAct(id: actID, record: .object(account)))
        }
        if acts.isEmpty || reporting == nil, unreadable > 0 {
            throw ToolFailureError("""
                \(unreadable) act account(s) of this turn could not be read, so whether it completed an act is unknown; \
                the settlement stays owed until they read.
                """, effects: .none)
        }
        if unreadable > 0, let (id, session, surface) = reporting {
            TurnTraceBus.fire(TurnTraceEvent(turnId: id, kind: "memory.promise.evidence", sessionId: session,
                surface: surface, payload: .object(["unreadable": .int(Int64(unreadable)),
                    "reason": .string("Unreadable act accounts cannot settle promises; readable siblings remain evidence.")]), turn: nil))
        }
        return MemoryManagerAct.joined(acts)
    }
}
