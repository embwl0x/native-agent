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

    static func saved(dataRoot: URL) -> Kept<[String: JSONValue]> {
        .at(path(dataRoot: dataRoot), empty: [:], form: .object(pretty: true) { _ = try snapshot(from: .object($0)) })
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

    @concurrent static func apply(
        _ patch: [String: JSONValue],
        dataRoot: URL,
        now: Date = Date()
    ) async -> SlackRuntimeStateWriteOutcome {
        do {
            try saved(dataRoot: dataRoot).edit(.startOver) { state in
                guard state.isEmpty || patch.contains(where: { state[$0.key] != $0.value }) else { return }
                state.merge(patch) { _, new in new }
                state["updatedAt"] = .string(NativeTimestampFormat.fractionalZulu(now))
            }
            return .stored
        } catch {
            return .unavailableWriteFailure
        }
    }
}
