import Synchronization
import Foundation
import PersistenceCore
// Blueprint: | `UserInitiatedSend.swift` | Exact user-requested contact send matching and one-shot consumption. |

public final class UserInitiatedSend: Sendable {

    public struct Resend: Sendable {
        let record: String
        let item: String
    }

    public let agent: String
    public let text: String
    let messageID: String?
    private let resend: Resend?
    private let spent = Atomic(false)

    init(agent: String, text: String, messageID: String? = nil, resend: Resend?) {
        self.agent = agent
        self.text = text
        self.messageID = messageID
        self.resend = resend
    }

    public convenience init(agent: String, text: String) {
        self.init(agent: agent, text: text, resend: nil)
    }

    package func matches(_ input: [String: JSONValue]) -> Bool {
        input["agent"] == .string(agent) && input["text"] == .string(text)
    }

    func replacement(for input: [String: JSONValue]) -> Resend? {
        matches(input) ? resend : nil
    }

    package func claim(tool: String, input: [String: JSONValue], surface: String) -> Bool {
        guard tool == "agent_message", surface == "chat", matches(input) else { return false }
        return !spent.exchange(true, ordering: .acquiringAndReleasing)
    }

    public var admitted: Bool {
        spent.load(ordering: .acquiring)
    }

    package static func refusal(_ detail: String) -> JSONValue {
        .object(["status": .string("blocked"), "sent": .bool(false), "completed": .bool(false),
                 "detail": .string(detail)])
    }
}
