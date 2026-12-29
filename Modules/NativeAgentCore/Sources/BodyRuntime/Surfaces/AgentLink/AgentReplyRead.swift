import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `AgentReplyRead.swift` | The exact call that reads a contact answer from its beginning, and the notice while it is being written. |

struct AgentReplyRead: Codable, Sendable {
    let door: String
    let session: String
    let request: String

    var call: [String: Any] {
        let arguments = ["session_id": session, "request_id": request]
        switch door {
        case "agent_reply": return ["tool": door, "arguments": arguments]
        case "tasks/get", "GetTask": return ["method": door, "params": ["id": "na3.\(session).\(request)"]]
        default: return ["method": "POST", "path": door, "body": arguments]
        }
    }

    var instruction: String {
        func quoted(_ value: String) -> String {
            var text = ""
            JSONValue.encodeString(value, into: &text)
            return text
        }
        if door == "tasks/get" || door == "GetTask" {
            let id = quoted("na3.\(session).\(request)")
            return "\(door)({\"id\":\(id)})"
        }
        let body = "{\"session_id\":\(quoted(session)),\"request_id\":\(quoted(request))}"
        return door == "agent_reply" ? "agent_reply(\(body))" : "POST \(door) \(body)"
    }

    func pending(held: Bool, detail: String? = nil) -> String {
        let field = door == "tasks/get" || door == "GetTask" ? "nativeagent.held_messages" : "held_messages"
        let later = held ? " The answer will come once in \(field) unless you read it first." : ""
        return "Still writing. Read from the start with \(instruction).\(later)" + (detail.map { " " + $0 } ?? "")
    }

    func left(_ taskID: String, held: AgentContactHeldResponse?) {
        do { _ = try held?.keep(self, taskID: taskID) }
        catch { nativeLog("Late answer %@ could not be held: %@", taskID, error.localizedDescription) }
    }

    func waiting(_ receipt: [String: Any], taskID: String, held: AgentContactHeldResponse?) -> [String: Any] {
        var result = receipt
        result["execution_terminal"] = false
        result["session_id"] = session
        result["request_id"] = request
        result["read_with"] = call
        do {
            let promised = try held?.keep(self, taskID: taskID) == true
            result["detail"] = pending(held: promised, detail: receipt["detail"] as? String)
        } catch {
            result["detail"] = pending(held: false) + " I couldn't hold the answer for your next call."
            result["held_error"] = NativeAgentSecretRedactor.redactText(error.localizedDescription)
        }
        return result
    }
}
