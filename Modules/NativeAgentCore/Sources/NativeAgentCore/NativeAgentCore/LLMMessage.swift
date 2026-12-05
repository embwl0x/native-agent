import Foundation
// Blueprint: | `LLMMessage.swift` | Structured messages and content blocks |

// Tool loops retain structured calls and results; each adapter owns its provider wire shape.

public enum LLMContentBlock: Sendable, Equatable {
    case text(String)
    /// Echo the provider-issued tool call ID in the matching result so the provider can pair them within the conversation.
    case toolUse(id: String, name: String, inputJSON: Data)
    /// A tool result must name a prior toolUse ID in the same conversation.
    case toolResult(toolUseId: String, content: String, isError: Bool)
    /// Images belong only on the current user message: putting them in system context churns the cached prefix, and replaying their bytes on later turns
    /// duplicates input. Persist history as metadata; non-vision adapters disclose the missing image capability.
    case image(mediaType: String, base64: String, name: String?, byteSize: Int)
}

/// Conversation-level system messages stay separate from turn context, which leads its own user message on every provider.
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
    /// Put image blocks before optional text as Anthropic recommends. Image-only requests are valid for vision adapters; non-vision flattening prepends a
    /// disclosure.
    public static func userWithImages(_ text: String, images: [LLMContentBlock]) -> LLMMessage {
        let trimmed = text
        let trailing: [LLMContentBlock] = trimmed.isEmpty ? [] : [.text(trimmed)]
        return LLMMessage(role: .user, content: images + trailing)
    }
}
