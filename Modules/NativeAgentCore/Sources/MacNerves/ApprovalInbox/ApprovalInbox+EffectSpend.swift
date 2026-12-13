import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `ApprovalInbox+EffectSpend.swift` | `ApprovalInbox`; Durable spend fences replay, not outcome. |

public enum ApprovalEffectSpendOutcome: String, Sendable, Equatable {
    case spent
    case alreadySpent
    case unavailable
}

extension ApprovalInbox {
    public static let effectSpendSchema = "approval-effect-spend.v1"
    static let effectSpendCap = 2000

    nonisolated var effectSpendPath: URL { Self.effectSpendPath(root: root) }

    public func consumeApprovedEffect(
        id: String,
        digest: String,
        action: String,
        surface: String
    ) async -> ApprovalEffectSpendOutcome {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let digest = digest.trimmingCharacters(in: .whitespacesAndNewlines)
        let action = action.trimmingCharacters(in: .whitespacesAndNewlines)
        let surface = surface.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !digest.isEmpty, !action.isEmpty, !surface.isEmpty else {
            return .unavailable
        }
        return await consumeApprovedEffect(id: id, marker: [
            "digest": .string(digest), "action": .string(action),
            "surface": .string(surface), "spentAt": .string(NativeTimestampFormat.fractionalZulu(Date())),
            "dispatched": .bool(false),
        ], at: effectSpendPath, schema: Self.effectSpendSchema, actionField: "action")
    }

    func consumeApprovedEffect(
        id: String, marker: [String: JSONValue], at path: URL, schema: String, actionField: String
    ) async -> ApprovalEffectSpendOutcome {
        do {
            return try await DurableFiles.withFileLock(path) {
                var spends = try Self.loadSpends(at: path, schema: schema, actionField: actionField)
                if spends[id] != nil { return .alreadySpent }
                spends[id] = .object(marker)
                if spends.count > Self.effectSpendCap {
                    let retainedIDs = Set(try Self.loadApprovalRowsChecked(
                        at: path.deletingLastPathComponent().appendingPathComponent("requests.json")
                    ).compactMap { ApprovalRecord(json: $0)?.id })
                    let ordered = spends.filter { !retainedIDs.contains($0.key) && $0.key != id }.sorted {
                        Self.effectSpentAt($0.value) < Self.effectSpentAt($1.value)
                    }
                    for entry in ordered.prefix(spends.count - Self.effectSpendCap) {
                        spends.removeValue(forKey: entry.key)
                    }
                }
                try await DurableFiles.writeJSON(
                    .object([
                        "schema": .string(schema),
                        "spends": .object(spends),
                    ]),
                    to: path
                )
                return .spent
            }
        } catch {
            return .unavailable
        }
    }

    func consumeApprovedReplayDispatch(
        id: String, matching matches: @Sendable ([String: JSONValue]) -> Bool
    ) async throws -> ApprovedReplayVerification {
        let path = effectSpendPath
        return try await DurableFiles.withFileLock(path) {
            var spends = try Self.loadSpends(at: path, schema: Self.effectSpendSchema, actionField: "action")
            guard case .object(var marker)? = spends[id] else { return .notSpentByExecutor }
            guard matches(marker) else { return .notSpentByExecutor }
            let dispatched = try Self.dispatchedState(marker)
            if dispatched { return .alreadyConsumed }
            marker["dispatched"] = .bool(true)
            spends[id] = .object(marker)
            try await DurableFiles.writeJSON(.object([
                "schema": .string(Self.effectSpendSchema), "spends": .object(spends),
            ]), to: path)
            return .verified
        }
    }

    nonisolated static func loadSpends(
        at path: URL, schema: String, actionField: String
    ) throws -> [String: JSONValue] {
        guard FileManager.default.fileExists(atPath: path.path) else { return [:] }
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            throw ApprovalInboxError.unavailable(
                underlying: "\(schema) spend store unreadable: \(error.localizedDescription)"
            )
        }
        return try decodeSpends(data, schema: schema, actionField: actionField)
    }

    nonisolated static func dispatchedState(_ marker: [String: JSONValue]) throws -> Bool {
        guard case .bool(let dispatched)? = marker["dispatched"] else {
            throw ApprovalInboxError.malformedResponse("approval effect spend marker has no valid dispatched state")
        }
        return dispatched
    }

    nonisolated static func decodeSpends(
        _ data: Data, schema: String, actionField: String, validateDispatch: Bool = false
    ) throws -> [String: JSONValue] {
        guard !data.isEmpty else {
            throw ApprovalInboxError.malformedResponse("\(schema) spend store exists but is empty")
        }
        let raw: JSONValue
        do {
            raw = try JSONValue.parse(data)
        } catch {
            throw ApprovalInboxError.malformedResponse(
                "\(schema) spend store contains malformed JSON: \(error.localizedDescription)"
            )
        }
        guard case .object(let root) = raw,
              root["schema"] == .string(schema),
              case .object(let spends)? = root["spends"] else {
            throw ApprovalInboxError.malformedResponse(
                "\(schema) spend store has an unsupported shape or schema"
            )
        }
        for (id, value) in spends {
            guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .object(let marker) = value,
                  case .string(let digest)? = marker["digest"], !digest.isEmpty,
                  case .string(let action)? = marker[actionField], !action.isEmpty,
                  case .string(let surface)? = marker["surface"], !surface.isEmpty,
                  case .string(let spentAt)? = marker["spentAt"], !spentAt.isEmpty else {
                throw ApprovalInboxError.malformedResponse(
                    "\(schema) spend store contains a malformed marker"
                )
            }
            if validateDispatch { _ = try dispatchedState(marker) }
        }
        return spends
    }

    private nonisolated static func effectSpentAt(_ value: JSONValue) -> String {
        JSONValue.stringOrEmpty(value.objectValue?["spentAt"])
    }
}
