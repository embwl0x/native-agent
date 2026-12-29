import Foundation
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentACPClient+Transcript.swift` | ACP transcript replay, prompt position, bounded reply and whole-text live redaction |

extension AgentACPClient {
    package enum Ending: String, Sendable {
        case endTurn = "end_turn"
        case maxTokens = "max_tokens"
        case maxTurnRequests = "max_turn_requests"
        case refusal, cancelled
        case permissionDenied = "permission_denied"
        case readback = "dry_run"

        init?(peerReason: String) {
            guard let ending = Self(rawValue: peerReason), ending != .permissionDenied, ending != .readback else { return nil }
            self = ending
        }

        package var conversationStatus: String {
            switch self {
            case .endTurn, .readback: "replied"
            case .refusal: "failed"
            case .cancelled, .maxTokens, .maxTurnRequests, .permissionDenied: rawValue
            }
        }
    }

    package struct Reply: Sendable {
        package let sessionID: String
        package let text: String
        package let ending: Ending
        package let continued: Bool
        package var truncated = false
        package var prompt: String? = nil
        package var place: Int? = nil
        package var model: String? = nil
        package var peerEnding: Ending? = nil
        package var completed: Bool { ending == .endTurn }
    }

    struct Transcript {
        private var text = ""
        private var textDropped = 0

        private mutating func keep(_ chunk: String) {
            guard textDropped == 0, text.utf8.count + chunk.utf8.count <= AgentLineProcess.lineLimit else { textDropped += chunk.utf8.count; return }
            text += chunk
        }
        var keptText: String {
            textDropped == 0 ? text
                : text + "\n[The answer went on for \(textDropped) more bytes that were not kept; ask for the rest in parts or as a file.]"
        }
        private(set) var replayedPrompt: String?
        var prompts: Int?
        var restoredHistory = false
        private var replayingPrompt = false
        var truncated: Bool { textDropped > 0 }

        mutating func beginTurn() {
            clearReply()
            replayedPrompt = nil
            restoredHistory = false
            replayingPrompt = false
        }

        mutating func clearReply() {
            text = ""
            textDropped = 0
        }

        mutating func receive(_ value: JSONValue, live: Bool, peerCredential: String?) -> JSONValue? {
            var event = value.objectValue ?? [:]
            let kind = event["sessionUpdate"]
            let content = event["content"]?.objectValue
            let isText = content?["type"] == .string("text")
            let chunk = isText ? content?["text"]?.stringValue : nil
            let agent = kind == .string("agent_message_chunk")
            if agent, live || restoredHistory, let chunk { keep(chunk) }
            guard live else {
                let user = kind == .string("user_message_chunk")
                if user {
                    restoredHistory = true
                    clearReply()
                    if !replayingPrompt { prompts = prompts.map { $0 + 1 } }
                    replayedPrompt = replayingPrompt ? [replayedPrompt, chunk].compactMap { $0 }.joined() : chunk
                }
                replayingPrompt = user
                return nil
            }
            guard value.objectValue != nil else { return value }
            func redacted(_ value: JSONValue) -> JSONValue {
                guard case .string(let value) = value else { return value }
                return .string(AgentPeerHTTP.redactLiveText(value, token: peerCredential))
            }
            if agent, isText, var content {
                content["text"] = .string(AgentPeerHTTP.redactLiveText(text, token: peerCredential))
                event["content"] = .object(content)
            } else if event["sessionUpdate"] == .string("tool_call"), let title = event["title"] {
                event["title"] = redacted(title)
            } else if event["sessionUpdate"] == .string("plan"), case .array(let entries)? = event["entries"] {
                event["entries"] = .array(entries.map { entry in
                    guard case .object(var entry) = entry, let content = entry["content"] else { return entry }
                    entry["content"] = redacted(content)
                    return .object(entry)
                })
            }
            return .object(event)
        }
    }
}
