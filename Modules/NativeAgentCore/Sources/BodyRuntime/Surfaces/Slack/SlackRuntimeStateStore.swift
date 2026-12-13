import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `SlackRuntimeStateStore.swift` | Checked Slack runtime diagnostic persistence. |

enum SlackRuntimeStateWriteOutcome: Sendable, Equatable {
    case stored
    case unavailableWriteFailure
}

enum SlackRuntimeStateStore {
    static func path(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("slack", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    static func snapshot(from value: JSONValue) throws -> SlackRuntimeStateFeed.Snapshot {
        guard case .object(let object) = value else {
            throw PersistenceCoreError.ioFailure("Slack runtime state is not a JSON object")
        }
        guard case .bool(let connected)? = object["connected"] else {
            throw PersistenceCoreError.ioFailure("Slack runtime state has no boolean connection flag")
        }
        guard case .string(let updatedAt)? = object["updatedAt"],
              NativeTimestampFormat.parseISO8601FractionalFirst(updatedAt) != nil else {
            throw PersistenceCoreError.ioFailure("Slack runtime state has no valid update timestamp")
        }
        let lastError: String?
        switch object["lastError"] {
        case .string(let detail)?: lastError = detail
        case nil, .null?: lastError = nil
        default: throw PersistenceCoreError.ioFailure("Slack runtime state has an invalid error field")
        }
        return .init(connected: connected, updatedAt: updatedAt,
                     hasReportedError: lastError?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false, lastError: lastError)
    }

    static func apply(
        _ patch: [String: JSONValue],
        dataRoot: URL,
        now: Date = Date()
    ) async -> SlackRuntimeStateWriteOutcome {
        let statePath = path(dataRoot: dataRoot)
        do {
            return try await DurableFiles.withFileLock(statePath) {
                var object = (try? JSONValue.parse(Data(contentsOf: statePath)))?.objectValue ?? [:]
                if !object.isEmpty, !patch.contains(where: { object[$0.key] != $0.value }) { return .stored }
                for (key, value) in patch {
                    object[key] = value
                }
                object["updatedAt"] = .string(NativeTimestampFormat.fractionalZulu(now))
                let updated = JSONValue.object(object)
                _ = try snapshot(from: updated)
                try await DurableFiles.writeJSON(updated, to: statePath)
                return .stored
            }
        } catch {
            return .unavailableWriteFailure
        }
    }
}
