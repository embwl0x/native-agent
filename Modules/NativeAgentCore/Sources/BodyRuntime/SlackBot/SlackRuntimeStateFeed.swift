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
        if FileManager.default.fileExists(
            atPath: stateDirectory.path,
            isDirectory: &stateDirectoryIsDirectory
        ), !stateDirectoryIsDirectory.boolValue {
            return .unavailable("Slack runtime state root is not a directory")
        }
        guard FileManager.default.fileExists(atPath: path.path) else { return .absent }
        do {
            let bytes = try Data(contentsOf: path)
            guard case .object(let object) = try JSONValue.parse(bytes) else {
                return .unavailable("Slack runtime state is not a JSON object")
            }
            guard case .bool(let connected)? = object["connected"] else {
                return .unavailable("Slack runtime state has no boolean connection flag")
            }
            guard case .string(let updatedAt)? = object["updatedAt"],
                  NativeTimestampFormat.parseISO8601FractionalFirst(updatedAt) != nil else {
                return .unavailable("Slack runtime state has no valid update timestamp")
            }
            let hasReportedError: Bool
            if let errorValue = object["lastError"] {
                switch errorValue {
                case .null:
                    hasReportedError = false
                case .string(let error):
                    hasReportedError = !error.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                default:
                    return .unavailable("Slack runtime state has an invalid error field")
                }
            } else {
                hasReportedError = false
            }

            let snapshot = Snapshot(
                connected: connected,
                updatedAt: updatedAt,
                hasReportedError: hasReportedError,
                lastError: {
                    if case .string(let detail)? = object["lastError"] { return detail }
                    return nil
                }()
            )
            if connected {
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
