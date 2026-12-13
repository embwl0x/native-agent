import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ApprovalInbox+RestoreFences.swift` | `ApprovalInbox.mergeRestoreFences`; Monotonic restore merge. |

extension ApprovalInbox {
    public nonisolated static let restoreScope = "workflows"

    public nonisolated static func mergeRestoreFences(
        safetyRoot: URL,
        targetRoot: URL,
        destinationRoot: URL,
        readLedger: (URL, URL) throws -> Data?
    ) throws -> [(path: URL, bytes: Data)] {
        var prepared: [(path: URL, bytes: Data)] = []
        func prepare(_ path: (URL) -> URL, merge: (Data?, Data?) throws -> JSONValue) throws {
            let safety = try readLedger(path(safetyRoot), safetyRoot)
            let target = try readLedger(path(targetRoot), targetRoot)
            let merged = try merge(safety, target)
            if safety != nil {
                prepared.append((path(destinationRoot), try merged.serializedData(pretty: true)))
            }
        }
        try prepare(effectSpendPath(root:)) { try mergeSpendStore(
            safety: $0,
            target: $1,
            schema: effectSpendSchema,
            actionField: "action"
        ) }
        try prepare(injectionSpendPath(root:)) { try mergeSpendStore(
            safety: $0,
            target: $1,
            schema: injectionSpendSchema,
            actionField: "tool"
        ) }
        try prepare(approvalsPath(root:), merge: mergeApprovalResolutionFacts(safety:target:))
        return prepared
    }

    nonisolated static func effectSpendPath(root: URL) -> URL {
        approvalsDirectory(root: root).appendingPathComponent("effect_spends.json")
    }

    nonisolated static func injectionSpendPath(root: URL) -> URL {
        approvalsDirectory(root: root).appendingPathComponent("injection_spends.json")
    }

    nonisolated static func approvalsPath(root: URL) -> URL {
        approvalsDirectory(root: root).appendingPathComponent("requests.json")
    }

    private nonisolated static func approvalsDirectory(root: URL) -> URL {
        root.appendingPathComponent(restoreScope, isDirectory: true)
            .appendingPathComponent("approvals", isDirectory: true)
    }

    private nonisolated static func mergeSpendStore(
        safety: Data?,
        target: Data?,
        schema: String,
        actionField: String
    ) throws -> JSONValue {
        func decode(_ data: Data) throws -> [String: JSONValue] {
            try decodeSpends(data, schema: schema, actionField: actionField, validateDispatch: schema == effectSpendSchema)
        }
        let kept = try safety.map(decode) ?? [:]
        var destination = try target.map(decode) ?? [:]
        for (id, marker) in kept { destination[id] = marker }
        return .object(["schema": .string(schema), "spends": .object(destination)])
    }

    private nonisolated static func mergeApprovalResolutionFacts(
        safety: Data?,
        target: Data?
    ) throws -> JSONValue {
        let safetyRows = try safety.map { try decodeApprovals($0).rows } ?? []
        var destination = try target.map { try decodeApprovals($0).rows } ?? []
        var destinationIndexes: [String: Int] = [:]
        for (index, value) in destination.enumerated() {
            if case .object(let object) = value,
               case .string(let id)? = object["id"] {
                destinationIndexes[id] = index
            }
        }

        for value in safetyRows {
            guard case .object(let safetyObject) = value,
                  case .string(let id)? = safetyObject["id"],
                  case .string(let status)? = safetyObject["status"], let state = ApprovalRecord.State(rawValue: status),
                  state.isTerminal || safetyObject["executedAction"] != nil else {
                continue
            }
            guard let index = destinationIndexes[id],
                  case .object(var targetObject) = destination[index] else {
                destinationIndexes[id] = destination.count
                destination.append(value)
                continue
            }
            func identity(_ payload: JSONValue?) -> JSONValue? {
                guard case .object(var fields)? = payload else { return payload }
                fields["waitingHeards"] = nil
                return .object(fields)
            }
            guard targetObject["action"] == safetyObject["action"],
                  identity(targetObject["payload"]) == identity(safetyObject["payload"]) else {
                throw ApprovalInboxError.malformedResponse("restore fence id \(id) refers to different approval identities")
            }
            if case .object(var payload)? = targetObject["payload"],
               case .object(let kept)? = safetyObject["payload"], case .array(let later)? = kept["waitingHeards"] {
                var waiting: [JSONValue] = if case .array(let ids)? = payload["waitingHeards"] { ids } else { [] }
                for heard in later where !waiting.contains(heard) { waiting.append(heard) }
                payload["waitingHeards"] = .array(waiting)
                targetObject["payload"] = .object(payload)
            }
            for key in [
                "status", "decision", "scope", "resolvedAt", "decidedBy",
                "resolutionProvenance", "executedAction", "detail",
                "chatContinuation",
            ] where safetyObject[key] != nil {
                targetObject[key] = safetyObject[key]
            }
            destination[index] = .object(targetObject)
        }
        try validateApprovalRows(destination)
        return .array(destination)
    }
}
