import Foundation
import Synchronization
import NativeAgentCore
// Blueprint: | `SlackSocketConnections.swift` | Live Slack socket ownership and connection registration. |

enum SlackSocketConnections {
    private static let sockets = Mutex([String: URLSessionWebSocketTask]())

    static func retain(_ socket: URLSessionWebSocketTask, dataRoot: URL) {
        sockets.withLock { $0[dataRoot.standardizedFileURL.path] = socket }
    }

    static func release(_ socket: URLSessionWebSocketTask, dataRoot: URL) {
        sockets.withLock {
            let key = dataRoot.standardizedFileURL.path
            if $0[key] === socket { $0.removeValue(forKey: key) }
        }
    }

    static func current(dataRoot: URL) -> URLSessionWebSocketTask? {
        sockets.withLock { $0[dataRoot.standardizedFileURL.path] }
    }
}
