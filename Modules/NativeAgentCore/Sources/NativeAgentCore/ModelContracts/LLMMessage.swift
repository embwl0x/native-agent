import Foundation
// Blueprint: | `LLMMessage.swift` | Structured messages and content blocks |


public enum LLMContentBlock: Sendable, Equatable {
    case text(String)
    case toolUse(id: String, name: String, inputJSON: Data)
    case toolResult(toolUseId: String, content: String, isError: Bool)
    case image(mediaType: String, base64: String, name: String?, byteSize: Int)
    case reasoning(LLMReasoning)

    package static func unseenPicture(_ reference: String) -> Self {
        .text("[Unseen picture: \(String(reflecting: reference))]")
    }
}

public struct LLMMessage: Sendable, Equatable {
    public enum Role: String, Sendable, Equatable { case user, assistant, system }
    public let role: Role
    public let content: [LLMContentBlock]
    private var boundary = false
    package var isAssistantReply: Bool { role == .assistant && !boundary }

    package static let roomBreak = "[Conversation boundary]"

    package static func separating(_ role: Role) -> Self {
        var message = Self(role: role == .assistant ? .user : .assistant, content: [.text(roomBreak)])
        message.boundary = true
        return message
    }

    public init(
        role: Role,
        content: [LLMContentBlock]
    ) {
        self.role = role
        self.content = content
    }

    public static func user(_ text: String) -> LLMMessage {
        LLMMessage(role: .user, content: [.text(text)])
    }
    public static func system(_ text: String) -> LLMMessage {
        LLMMessage(role: .system, content: [.text(text)])
    }
    public static func assistantText(_ text: String) -> LLMMessage {
        LLMMessage(role: .assistant, content: [.text(text)])
    }
    public static func userWithImages(_ text: String, images: [LLMContentBlock]) -> LLMMessage {
        let trimmed = text
        let trailing: [LLMContentBlock] = trimmed.isEmpty ? [] : [.text(trimmed)]
        return LLMMessage(role: .user, content: images + trailing)
    }
}

extension [LLMMessage] {
    package mutating func appendUserText(_ text: String) { appendUser([.text(text)]) }

    package mutating func appendUser(_ blocks: [LLMContentBlock]) {
        guard let last, last.role == .user else { return append(LLMMessage(role: .user, content: blocks)) }
        var blocks = blocks
        if case .text(let before)? = last.content.last, case .text(let next)? = blocks.first, !before.hasSuffix("\n") {
            blocks[0] = .text("\n\n" + next)
        }
        self[count - 1] = LLMMessage(role: .user, content: last.content + blocks)
    }
}
