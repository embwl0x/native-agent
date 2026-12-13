import Foundation
// Blueprint: | `LLMMessage.swift` | Structured messages and content blocks |


public enum LLMContentBlock: Sendable, Equatable {
    case text(String)
    case toolUse(id: String, name: String, inputJSON: Data)
    case toolResult(toolUseId: String, content: String, isError: Bool)
    case image(mediaType: String, base64: String, name: String?, byteSize: Int)
}

public struct LLMMessage: Sendable, Equatable {
    public enum Role: String, Sendable, Equatable { case user, assistant, system }
    public let role: Role
    public let content: [LLMContentBlock]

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
