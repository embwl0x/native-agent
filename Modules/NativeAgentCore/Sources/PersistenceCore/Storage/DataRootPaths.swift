import Foundation
import NativeAgentCore
// Blueprint: | `DataRootPaths.swift` | Build canonical chat, conversation view and memory paths beneath a data root |

package enum DataRootPaths {
    package static func chatDirectory(in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("chat", isDirectory: true)
    }

    package static func chatSessionIndex(in dataRoot: URL) -> URL {
        chatDirectory(in: dataRoot).appendingPathComponent("sessions.json")
    }

    package static func transcriptSource(_ session: String) -> String {
        "chat/messages/\(session).jsonl"
    }

    package static func liveTranscript(_ session: String, in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent(transcriptSource(session))
    }

    package static func chatViews(of session: String, in dataRoot: URL) -> URL? {
        NativeAgentChatSessionID.normalizedPathComponent(session).map {
            chatDirectory(in: dataRoot).appendingPathComponent("views", isDirectory: true).appendingPathComponent($0, isDirectory: true)
        }
    }

    package static func memoryDatabase(in dataRoot: URL) -> URL {
        dataRoot.appendingPathComponent("memory", isDirectory: true).appendingPathComponent("memory.sqlite")
    }
}
