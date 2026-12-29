import CryptoKit
import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import SenseCore
import Synchronization
// Blueprint: | `DoorOperations.swift` | Bound action outcomes in completion order by outer invocation, projected once per result and together on the first |

final class DoorOperations: NativeAgentCore.TurnPart, Sendable {
    static let unset: DoorOperations? = nil
    let turnID: String

    private enum Parent: Hashable, Sendable {
        case call(String), automatic, unknown
    }

    private struct Batch: Sendable {
        var rows: [Parent: [[String: JSONValue]]] = [:]
        var truncated: Set<Parent> = []
        var order: Int64 = 0
    }

    private struct Pending {
        var batch = Batch()
        var key: SymmetricKey?
        var closed = false
    }
    private let pending = Mutex(Pending())

    init(_ turnID: String) { self.turnID = turnID }

    func record(_ action: AppAction, args: [String: JSONValue], ran: (receipt: JSONValue, result: JSONValue), turn: Turn) {
        let result = ran.result, receipt = ran.receipt.objectValue
        let fields = result.objectValue
        let reply = ToolResult(result)
        let landed = reply.effects == .occurred || reply.effects == .partial
        guard fields?["execution"] != .string("not_run") else { return }
        if !landed, ChatToolOutcome.isWaitingOnPerson(result) || reply.said("needs_person") || reply.said("refused") { return }
        let uncertain = reply.outcome == .unknown || reply.effects == .unknown
        let succeeded = reply.outcome == .succeeded && !uncertain
        var effect: String?
        if case .bool(let read)? = receipt?["read_only"] {
            if read, succeeded { effect = "read" }
            if !read, landed || (succeeded && reply.effects == nil) {
                effect = receipt?["irreversible"] == .bool(true) ? "irreversible" : "write"
            }
        }
        append(action, args: args, status: uncertain ? "uncertain" : succeeded ? "succeeded" : "failed", effect: effect,
               version: fields?["version"]?.stringValue ?? fields?["candidate_digest"]?.stringValue ?? fields?["content_digest"]?.stringValue
                   ?? fields?["source"]?.objectValue?["version"]?.stringValue,
               delivery: fields?["delivery"]?.stringValue, turn: turn)
    }

    func record(_ action: AppAction, args: [String: JSONValue], thrown error: Error, turn: Turn) {
        let effects = (error as? ToolFailureError)?.effects
        if effects == ToolFailureError.Effects.none { return }
        append(action, args: args, status: "uncertain", effect: nil, version: nil, delivery: nil, turn: turn)
    }

    private func append(_ action: AppAction, args: [String: JSONValue], status: String, effect: String?, version: String?,
                        delivery: String?, turn: Turn) {
        var row: [String: JSONValue] = ["action": .string(action.id), "status": .string(status)]
        row["effect"] = effect.map(JSONValue.string)
        row["version"] = version.map(JSONValue.string)
        row["delivery"] = delivery.map(JSONValue.string)
        if case .bool(let expects)? = args["expects_reply"] { row["expects_reply"] = .bool(expects) }
        let automatic = TurnTraceContext.automaticOrigin != nil
        let parent = turn.outerInvocationID.map(Parent.call) ?? (automatic ? .automatic : .unknown)
        if automatic { row["automatic"] = .bool(true) }
        pending.withLock { held in
            guard !held.closed else { return }
            guard held.batch.rows[parent, default: []].count < 32 else { held.batch.truncated.insert(parent); return }
            let names = !action.subject.isEmpty ? action.subject : args["id"] != nil ? ["id"] : args["kind"] != nil ? ["kind"] : []
            let subjects = names.compactMap { name -> JSONValue? in
                guard let value = args[name], value != .null else { return nil }
                if case .string(let text) = value { return .string(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
                return value
            }
            if !subjects.isEmpty, subjects.count == names.count,
               let bytes = try? JSONValue.array([.string("nativeagent.turn.target.v1"), .string(turnID), .string(action.page)]
                   + subjects).serializedData(pretty: false) {
                if held.key == nil { held.key = try? ManifestSigner(dataRoot: turn.dataRoot).existingSigningKey() }
                if let key = held.key {
                    row["target"] = .string(Data(HMAC<SHA256>.authenticationCode(for: bytes, using: key)).base64EncodedString())
                }
            }
            row["order"] = .int(held.batch.order)
            held.batch.order += 1
            held.batch.rows[parent, default: []].append(row)
        }
    }

    static func take(from turn: Turn, invocations: [String]) -> [[String: JSONValue]] {
        var batch = turn[DoorOperations.self]?.pending.withLock { held in
            defer { held.batch = Batch() }
            return held.batch
        } ?? Batch()
        var results = invocations.enumerated().map { slot, id -> [String: JSONValue] in
            let parent = Parent.call(id)
            let rows = batch.rows.removeValue(forKey: parent) ?? []
            let did = rows.map { naming(.int(Int64(slot)), in: $0) }
            return ["did": .object(["operations": .array(did), "truncated": .bool(batch.truncated.contains(parent))])]
        }
        guard !results.isEmpty else { return results }
        let outside: [JSONValue] = batch.rows.flatMap { parent, rows in
            rows.map { naming(.string(parent == .automatic ? "automatic" : "unknown"), in: $0) }
        }
        results[0]["roundStart"] = .object(["count": .int(Int64(results.count)), "outside": .array(outside),
                                             "truncated": .bool(!batch.truncated.isEmpty)])
        return results
    }

    private static func naming(_ parent: JSONValue, in row: [String: JSONValue]) -> JSONValue {
        var fields = row
        fields["parent"] = parent
        return .object(fields)
    }

    static func presentRound(in event: inout [String: JSONValue], log: ArraySlice<JSONValue>) {
        guard let start = event.removeValue(forKey: "roundStart")?.objectValue,
              let count = start["count"]?.exactIntegerValue, count > 0 else { return }
        var rows = start["outside"]?.arrayValue ?? []
        var truncated = start["truncated"] == .bool(true) || log.count < count
        for entry in log.prefix(count) {
            guard let did = entry.objectValue?["event"]?.objectValue?["did"]?.objectValue,
                  let operations = did["operations"]?.arrayValue else { truncated = true; continue }
            rows += operations
        }
        let ordered = rows.compactMap { row -> (order: Int, row: JSONValue)? in
            guard let order = row.objectValue?["order"]?.exactIntegerValue else { return nil }
            return (order, row)
        }.sorted { $0.order < $1.order }
        event["round"] = .object(["operations": .array(ordered.map(\.row)), "truncated": .bool(truncated || ordered.count != rows.count)])
    }

    func close() { pending.withLock { $0 = Pending(closed: true) } }
}
