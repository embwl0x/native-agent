import NativeAgentCore
import PersistenceCore
// Blueprint: | `ChatToolInvocation+AppExecution.swift` | Held execution and interaction wait |

enum HostInteractionWait: ToolInvocationPart {
    static let unset: (@Sendable (InlineInteraction, String, [String: JSONValue], Turn) async -> JSONValue)? = nil
}

enum CallExecution: ToolInvocationPart {
    static let unset: AppActionExecution? = nil
}

extension ChatToolInvocation {
    var callExecution: AppActionExecution {
        if let held = self[CallExecution.self] { return held.receiving(self) }
        return AppActionExecution(invocation: self, deadlines: deadlines, turnWork: .init(toolInvocation: self))
    }
}
