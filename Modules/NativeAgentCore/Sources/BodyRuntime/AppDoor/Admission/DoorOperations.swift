import CryptoKit
import DeskCore
import Foundation
import MacNerves
import NativeAgentCore
import PersistenceCore
import Synchronization
// Blueprint: | `DoorOperations.swift` | Live action outcomes for the next result event and review pages held only for this turn |

final class DoorOperations: NativeAgentCore.TurnPart, Sendable {
    static let unset: DoorOperations? = nil
    let turnID: String

    private struct Pending {
        var rows: [JSONValue] = []
        var truncated = false
        var reviews: [String: ReviewedPage] = [:]
        var key: SymmetricKey?
        var closed = false
    }
    private let pending = Mutex(Pending())
    static var empty: JSONValue { .object(["operations": .array([]), "truncated": .bool(false)]) }

    init(_ turnID: String) { self.turnID = turnID }

    func record(_ action: AppAction, args: [String: JSONValue], result: JSONValue, root: URL) {
        let fields = result.objectValue
        let reply = ToolResult(result)
        let landed = reply.effects == .occurred || reply.effects == .partial
        guard fields?["execution"] != .string("not_run") else { return }
        if !landed, ChatToolOutcome.isWaitingOnPerson(result) || reply.said("needs_person") || reply.said("refused") { return }
        let uncertain = reply.outcome == .unknown || reply.effects == .unknown
        let succeeded = reply.outcome == .succeeded && !uncertain
        var effect: String?
        if action.read, succeeded { effect = "read" }
        if !action.read, landed || (succeeded && reply.effects == nil) { effect = action.irreversible ? "irreversible" : "write" }
        append(action, args: args, status: uncertain ? "uncertain" : succeeded ? "succeeded" : "failed", effect: effect,
               version: fields?["version"]?.stringValue ?? fields?["candidate_digest"]?.stringValue ?? fields?["content_digest"]?.stringValue
                   ?? fields?["source"]?.objectValue?["version"]?.stringValue,
               delivery: fields?["delivery"]?.stringValue, root: root)
    }

    func record(_ action: AppAction, args: [String: JSONValue], thrown error: Error, root: URL) {
        let effects = (error as? ToolFailureError)?.effects
        if effects == ToolFailureError.Effects.none { return }
        append(action, args: args, status: "uncertain", effect: nil, version: nil, delivery: nil, root: root)
    }

    private func append(_ action: AppAction, args: [String: JSONValue], status: String, effect: String?, version: String?,
                        delivery: String?, root: URL) {
        var row: [String: JSONValue] = ["action": .string(action.id), "status": .string(status)]
        row["effect"] = effect.map(JSONValue.string)
        row["version"] = version.map(JSONValue.string)
        row["delivery"] = delivery.map(JSONValue.string)
        if case .bool(let expects)? = args["expects_reply"] { row["expects_reply"] = .bool(expects) }
        pending.withLock { held in
            guard !held.closed else { return }
            guard held.rows.count < 32 else { held.truncated = true; return }
            let names = !action.subject.isEmpty ? action.subject : args["id"] != nil ? ["id"] : args["kind"] != nil ? ["kind"] : []
            let subjects = names.compactMap { name -> JSONValue? in
                guard let value = args[name], value != .null else { return nil }
                if case .string(let text) = value { return .string(text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) }
                return value
            }
            if !subjects.isEmpty, subjects.count == names.count,
               let bytes = try? JSONValue.array([.string("nativeagent.turn.target.v1"), .string(turnID), .string(action.page)]
                   + subjects).serializedData(pretty: false) {
                if held.key == nil { held.key = try? ManifestSigner(dataRoot: root).existingSigningKey() }
                if let key = held.key {
                    row["target"] = .string(Data(HMAC<SHA256>.authenticationCode(for: bytes, using: key)).base64EncodedString())
                }
            }
            held.rows.append(.object(row))
        }
    }

    struct ReviewedPage: Sendable {
        let handle: String
        let alias: String
        let revision: String
        let review: DeskReview
    }

    func offer(_ page: ReviewedPage) -> String? {
        pending.withLock { held in
            guard !held.closed, held.reviews.count < 32 else { return nil }
            let id = UUID().uuidString
            held.reviews[id] = page
            return id
        }
    }

    func offered(_ id: String) -> ReviewedPage? {
        pending.withLock { $0.reviews[id] }
    }

    func take() -> JSONValue {
        pending.withLock { held in
            let value: JSONValue = .object(["operations": .array(held.rows), "truncated": .bool(held.truncated)])
            held.rows = []
            held.truncated = false
            return value
        }
    }

    func close() { pending.withLock { $0 = Pending(closed: true) } }
}
