import Foundation
import NativeAgentCore
import PersistenceCore
import MacNerves
import SenseCore
// Blueprint: | `ChatToolPlatformPort.swift` | Platform chat adapters |

/// Desktop effects require the app's platform adapters.
/// The `Parts.Invocation` they take is the calling turn's own app door, so an authored ability (`grok-bot-setup`, `desktop-courier`) runs under it.
public struct ChatToolPlatformPort: Sendable {
    public let grok: @Sendable ([String: JSONValue], URL, String, Turn, Parts.Invocation) async -> JSONValue
    public let desktopChat: @Sendable ([String: JSONValue], URL, Turn, MacOperationContext, AgentConversationContext) async -> JSONValue
    public let desktop: @Sendable ([String: JSONValue], SwiftToolDispatcher, String, Turn, ChatTurnWork, MacOperationContext,
        AgentConversationContext, Parts.Invocation) async -> JSONValue
    public init(
        grok: @escaping @Sendable ([String: JSONValue], URL, String, Turn, Parts.Invocation) async -> JSONValue,
        desktopChat: @escaping @Sendable ([String: JSONValue], URL, Turn, MacOperationContext, AgentConversationContext) async -> JSONValue,
        desktop: @escaping @Sendable ([String: JSONValue], SwiftToolDispatcher, String, Turn, ChatTurnWork, MacOperationContext,
            AgentConversationContext, Parts.Invocation) async -> JSONValue
    ) { self.grok = grok; self.desktopChat = desktopChat; self.desktop = desktop }
}
