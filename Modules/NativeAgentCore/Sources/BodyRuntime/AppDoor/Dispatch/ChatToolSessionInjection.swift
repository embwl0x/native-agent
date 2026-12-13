import Foundation
import NativeAgentCore
import PersistenceCore
import MindCore
// Blueprint: | `ChatToolSessionInjection.swift` | `ChatToolSessionInjection`: Caller input cannot verify identity. |

package enum ChatToolSessionInjection {
    package static func explicitSessionId(in input: [String: JSONValue]) -> String {
        JSONValue.firstTrimmedString(input, keys: ["__session_id", "session_id"]) ?? ""
    }

    package static func currentSession(turn: Turn) -> String? {
        [turn.verifiedSessionID, turn.session]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }

    package static func apply(turn: Turn, toolName: String, input: [String: JSONValue]) -> [String: JSONValue] {
        apply(toolName: toolName, input: input, sessionId: currentSession(turn: turn))
    }

    package static func apply(
        toolName: String,
        input: [String: JSONValue],
        sessionId: String?
    ) -> [String: JSONValue] {
        guard let sessionId,
              !sessionId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return input
        }
        var out = input
        out["__session_id"] = .string(sessionId)
        if toolName == "scratchpad_read", (out["session_id"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            out["session_id"] = .string(sessionId)
        }
        if toolName == "search_chat_history" {
            out["current_session_id"] = .string(sessionId)
        }
        if toolName == "tool_result_page" {
            let hasSession: Bool = {
                if case .string(let s) = out["session_id"] ?? .null,
                   !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return true
                }
                return false
            }()
            if !hasSession {
                out["session_id"] = .string(sessionId)
            }
        }
        return out
    }
}
