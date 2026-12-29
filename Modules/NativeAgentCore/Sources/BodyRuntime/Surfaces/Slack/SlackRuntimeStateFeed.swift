import Foundation
import NativeAgentShared
import NativeAgentCore
import PersistenceCore
// Blueprint: | `SlackRuntimeStateFeed.swift` | Public Slack health projection from live ownership and retained diagnostics. |

public enum SlackRuntimeStateFeed {

    public struct Snapshot: Equatable, Sendable {
        public let connected: Bool
        public let updatedAt: String
        public let hasReportedError: Bool
        public let lastError: String?
    }

    public enum Observation: Equatable, Sendable {
        case absent
        case current(Snapshot)
        case unavailable(String)
    }

    public static func read(dataRoot: URL) -> Observation {
        let path = SlackRuntimeStateStore.path(dataRoot: dataRoot)
        var stateDirectoryIsDirectory = ObjCBool(false)
        let stateDirectory = path.deletingLastPathComponent()
        if unsafe FileManager.default.fileExists(
            atPath: stateDirectory.path,
            isDirectory: &stateDirectoryIsDirectory
        ), !stateDirectoryIsDirectory.boolValue {
            return .unavailable("Slack runtime state root is not a directory")
        }
        do {
            let state = try SlackRuntimeStateStore.saved(dataRoot: dataRoot).read()
            guard !state.isEmpty else { return .absent }
            let snapshot = try SlackRuntimeStateStore.snapshot(from: .object(state))
            if snapshot.connected {
                guard let socket = SlackSocketConnections.current(dataRoot: dataRoot), socket.state == .running else {
                    return .unavailable("Saved Slack connection has no running socket owner; wait for Socket Mode to connect or switch it off.")
                }
            }
            return .current(snapshot)
        } catch {
            return .unavailable("Slack runtime state could not be read: \(error.localizedDescription)")
        }
    }
}
