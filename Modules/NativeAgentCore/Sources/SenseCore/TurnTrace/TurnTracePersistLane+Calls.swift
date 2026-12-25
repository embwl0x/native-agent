import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `TurnTracePersistLane+Calls.swift` | Filter kept calls by conversation, time, turn and receipt before the newest-first limit |

package struct KeptCall: Codable, Sendable {
    package let action: String
    package let args: [String: JSONValue]
    package let at: String
    package let receiptID: String?
}

extension TurnTracePersistLane {
    @concurrent package func keptCalls(of action: String, limit: Int, bytes: Int, together: Bool = false, since: Date?, through: Date?,
                                       sessionID: String?, turnID: String? = nil, receiptIDs: Set<String>? = nil) async throws
        -> (calls: [KeptCall], more: Date?) {
        var query = try Deed.query(doing: action, nested: true)
        query.conversation = sessionID
        query.subjects = turnID.map { [$0] }
        query.closingDispatchIDs = receiptIDs
        query.from = since
        query.through = through
        query.holding["$.payload.name"] = try JSONValue.string("app").serialize(pretty: false)
        query.bearingObject = ["$.payload.\(TurnTraceEvent.calledKey)"]
        let kept = try await store.visitDetails(query, into: (calls: [KeptCall](), bytes: 0, last: Date?.none, more: false)) { kept, detail in
            guard let payload = try JSONValue.parse(detail.row).objectValue?["payload"]?.objectValue,
                  let deed = Deed(turn: detail.subject, fields: payload), !deed.wrapper, deed.action == action,
                  let args = payload[TurnTraceEvent.calledKey]?.objectValue else { return true }
            let call = KeptCall(action: action, args: args, at: detail.at.formatted(.iso8601),
                                receiptID: turnID != nil || receiptIDs != nil ? deed.key.id : nil)
            kept.bytes += try JSONValue.object(args).serializedData(pretty: false).count
            guard kept.calls.isEmpty || together && kept.last == detail.at || kept.calls.count < limit && kept.bytes <= bytes else {
                kept.more = true
                return false
            }
            kept.calls.append(call)
            kept.last = detail.at
            return true
        }
        return (kept.calls, kept.more ? kept.last : nil)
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
