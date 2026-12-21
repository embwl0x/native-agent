import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnTracePersistLane+Calls.swift` | Select top-level and nested kept calls with conversation and cutoff applied before the newest-first limit |

extension TurnTracePersistLane {
    @concurrent package func keptCalls(of action: String, limit: Int, since: Date?, through: Date?, sessionID: String?) async throws -> [JSONValue] {
        var query = try Deed.query(doing: action, nested: true)
        query.conversation = sessionID
        query.from = since
        query.through = through
        (query.limit, query.newestFirst) = (limit, true)
        query.holding["$.payload.name"] = try JSONValue.string("app").serialize(pretty: false)
        query.bearingObject = ["$.payload.\(TurnTraceEvent.calledKey)"]
        return try await store.details(query).compactMap { detail -> JSONValue? in
            guard let payload = try JSONValue.parse(detail.row).objectValue?["payload"]?.objectValue,
                  let deed = Deed(turn: detail.subject, fields: payload), !deed.wrapper, deed.action == action,
                  let args = payload[TurnTraceEvent.calledKey]?.objectValue else { return nil }
            return .object(["action": .string(action), "args": .object(args), "at": .string(detail.at.formatted(.iso8601))])
        }
    }

    package static func withoutCalled(_ payload: [String: JSONValue]) -> [String: JSONValue] {
        var payload = payload
        payload.removeValue(forKey: TurnTraceEvent.calledKey)
        return payload
    }

    package static func withoutCalled(row: JSONValue) -> JSONValue {
        guard case .object(var fields) = row, let payload = fields["payload"]?.objectValue,
              payload[TurnTraceEvent.calledKey] != nil else { return row }
        fields["payload"] = .object(withoutCalled(payload))
        return .object(fields)
    }
}
