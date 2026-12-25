import DeskCore
import Foundation
import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `StepThing.swift` | `StepThing`: the one thing a finished step read or opened, as the link that opens it for the user: a file at the path its owner resolved in the answer, a Desk item, a memory, a message, a web page, an agent's thread or a page of the app; a step has it only when every operation in it names that same thing |

enum StepThing {
    static func link(_ name: String, input: JSONValue, answer: JSONValue) -> String? {
        guard let given = input.objectValue, let answer = answer.objectValue else { return nil }
        let call = name == "app" ? ToolNameAliases.normalizedBatchStep(given) : given
        let links: [String?]
        if let steps = call["actions"]?.arrayValue, !steps.isEmpty {
            var answers: [Int64: [String: JSONValue]] = [:]
            for receipt in answer["receipts"]?.arrayValue ?? [] {
                if let fields = receipt.objectValue, case .int(let step)? = fields["step"] { answers[step] = fields }
            }
            links = steps.enumerated().map { index, step in
                guard let step = step.objectValue, let answer = answers[Int64(index + 1)] else { return nil }
                return place("app", ToolNameAliases.normalizedBatchStep(step), answer)
            }
        } else { links = [place(name, call, answer)] }
        guard let first = links.first, let link = first, links.allSatisfy({ $0 == link }), NativeAppSecretRedactor.redactText(link) == link,
              link.hasPrefix("file:/") || FaceLink(link) != nil else { return nil }
        return link
    }

    private static func place(_ name: String, _ call: [String: JSONValue], _ answer: [String: JSONValue]) -> String? {
        let result = answer["result"]?.objectValue ?? answer
        if let agent = answer["agent_id"]?.trimmedString ?? result["agent_id"]?.trimmedString { return "page:home/agent/" + agent }
        if name == "app", call["action"]?.trimmedString == nil {
            guard call["script"] == nil, call["find"] == nil, let page = call["page"]?.trimmedString?.lowercased(),
                  !["home", "chat"].contains(page) else { return nil }
            return "page:" + page + (call["item"]?.trimmedString.map { "/" + $0 } ?? "")
        }
        let shown = ToolNameAliases.shown(name, input: .object(call)), args = shown.input.objectValue ?? [:]
        switch ToolNameAliases.appAction(shown.name, input: args) ?? shown.name {
        case "files.read", "files.excerpt", "files.info", "files.list":
            guard result["files"] == nil, result["ok"] != .bool(false) else { return nil }
            return result["path"]?.trimmedString.map { "file:" + $0 }
        case "desk.read": return args["handle"]?.trimmedString.map { "page:desk/" + $0 }
        case "memory.recall": return args["memory_id"]?.trimmedString.map { MemoriesFaceTarget.memory($0).link }
        case "chat.message":
            guard let session = args["session_id"]?.trimmedString, let message = args["message_id"]?.trimmedString else { return nil }
            return "message:" + session + "/" + message
        case "web.read", "browser.open": return args["url"]?.trimmedString.map { "url:" + $0 }
        default: return nil
        }
    }
}
