import DeskCore
import NativeAgentShared
// Blueprint: | `ChatToolCatalogSnapshot+Status.swift` | Read checked tool availability from a catalog snapshot |

extension ChatToolCatalogSnapshot {
    public func status(for tool: ChatCatalogTool) -> ToolCatalogStatus {
        let name = TextNormalization.trimmedLowercased(tool.name)
        if !name.isEmpty, (builderPolicyLocked + macAppPolicyLocked).map(TextNormalization.trimmedLowercased).contains(name) { return .locked }
        switch (tool.trustDecision, tool.availableNow) {
        case (.block?, _): return .blocked
        case (_, false?): return .unavailable
        case (.ask?, true?): return .approval
        case (.allow?, true?):
            if !name.isEmpty, alwaysOnTools.map(TextNormalization.trimmedLowercased).contains(name) { return .active }
            return tool.modelVisible == nil ? .unknown : .available
        default: return .unknown
        }
    }
}
