import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
import os
// Blueprint: | `SlackRuntimeStateStore.swift` | Checked Slack runtime diagnostic persistence. |

/// Unreadable diagnostic evidence must not be overwritten and misrepresented as fresh healthy state.
enum SlackRuntimeStateWriteOutcome: Sendable, Equatable {
    case stored
    case unavailableMalformedExistingState
    case unavailableWriteFailure
}

enum SlackRuntimeStateStore {
    static func path(dataRoot: URL) -> URL {
        dataRoot
            .appendingPathComponent("slack", isDirectory: true)
            .appendingPathComponent("state.json")
    }

    static func apply(
        _ patch: [String: JSONValue],
        dataRoot: URL,
        now: Date = Date()
    ) async -> SlackRuntimeStateWriteOutcome {
        let statePath = path(dataRoot: dataRoot)
        do {
            return try await SwiftNativePersistenceCore.withFileLock(statePath) {
                var object: [String: JSONValue] = [:]
                if FileManager.default.fileExists(atPath: statePath.path) {
                    let bytes = try Data(contentsOf: statePath)
                    let decoded: JSONValue
                    do {
                        decoded = try JSONValue.parse(bytes)
                    } catch {
                        return .unavailableMalformedExistingState
                    }
                    guard case .object(let existing) = decoded else {
                        return .unavailableMalformedExistingState
                    }
                    object = existing
                }
                guard patch.contains(where: { object[$0.key] != $0.value }) else { return .stored }
                for (key, value) in patch {
                    object[key] = value
                }
                object["updatedAt"] = .string(NativeTimestampFormat.fractionalZulu(now))
                try await SwiftNativePersistenceCore.writeJSON(.object(object), to: statePath)
                return .stored
            }
        } catch {
            return .unavailableWriteFailure
        }
    }
}
