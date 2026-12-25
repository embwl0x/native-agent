import Foundation
import NativeAgentCore
import PersistenceCore
import ProviderRouting
import SenseCore
import Synchronization
// Blueprint: | `SessionRequestHold.swift` | `SessionRequestHold`: what a turn's requests hold from building to sending: the route's place, resolved once for the turn, its density, once for each request, and each time the held place moved on, recorded as `context.tail.cut` only when the request goes out |

package final class SessionRequestHold: Sendable {
    private struct Held {
        var route: (model: String, provider: String?, usage: LLMCallTraceRecorder.RouteUsage, sent: Bool)?
        var moves: [[String: JSONValue]] = []
    }

    private let held = Mutex(Held())

    package init() {}

    func usage(model: String, provider: String?,
               resolving: () throws -> LLMCallTraceRecorder.RouteUsage) throws -> LLMCallTraceRecorder.RouteUsage {
        let route = held.withLock { $0.route }.flatMap { $0.model == model && $0.provider == provider ? $0 : nil }
        if let route, !route.sent { return route.usage }
        let read = try resolving()
        let usage = route.map { read.holding($0.usage.place) } ?? read
        held.withLock { $0.route = (model, provider, usage, false) }
        return usage
    }

    func moved(in tail: SessionHistoryTail, from: (row: Int, window: String), to: (row: Int, window: String), cause: String,
               fields: [String: JSONValue] = [:]) {
        guard to.row > from.row else { return }
        let letGo = tail.released(from: from.row, to: to.row)
        let move = fields.merging([
            "cause": .string(cause), "priorWindow": .string(from.window), "nextWindow": .string(to.window),
            "releasedRows": .int(Int64(to.row - from.row)), "releasedExchanges": .int(Int64(letGo.exchanges)),
            "releasedCharacters": .int(Int64(letGo.characters)),
            "droppedRows": .int(Int64(to.row)), "retainedRows": .int(Int64(tail.rowCount - to.row))
        ]) { _, fact in fact }
        held.withLock { $0.moves.append(move) }
    }

    func sent(sessionID: String?, surface: String, turn: Turn) {
        let moves = held.withLock { held in
            defer {
                held.moves = []
                held.route?.sent = true
            }
            return held.moves
        }
        for move in moves {
            TurnTraceBus.fireFromContext(kind: "context.tail.cut", sessionId: sessionID, surface: surface, payload: .object(move), turn: turn)
        }
    }
}
