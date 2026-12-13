import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `ChatToolPlatformPort.swift` | Platform chat adapters |

public struct ChatToolPlatformPort: Sendable {
    public let grok: @Sendable ([String: JSONValue], URL, String, Turn, Parts.Invocation) async -> JSONValue
    public let desktopChat: @Sendable ([String: JSONValue], URL, Turn, MacOperationContext, AgentConversationContext) async -> JSONValue
    public let desktop: @Sendable ([String: JSONValue], ToolDispatcher, String, Turn, ChatTurnWork, MacOperationContext,
        AgentConversationContext, Parts.Invocation) async -> JSONValue
    public init(
        grok: @escaping @Sendable ([String: JSONValue], URL, String, Turn, Parts.Invocation) async -> JSONValue,
        desktopChat: @escaping @Sendable ([String: JSONValue], URL, Turn, MacOperationContext, AgentConversationContext) async -> JSONValue,
        desktop: @escaping @Sendable ([String: JSONValue], ToolDispatcher, String, Turn, ChatTurnWork, MacOperationContext,
            AgentConversationContext, Parts.Invocation) async -> JSONValue
    ) { self.grok = grok; self.desktopChat = desktopChat; self.desktop = desktop }
}
