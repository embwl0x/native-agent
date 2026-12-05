import DeskCore
import NativeAgentShared
// Blueprint: | `ChatToolCatalogSnapshot+Status.swift` | Read checked tool availability from a catalog snapshot |

extension ChatToolCatalogSnapshot {
    public func status(for tool: ChatCatalogTool) -> ToolCatalogStatus {
        let name = TextNormalization.trimmedLowercased(tool.name)
        if !name.isEmpty, (builderPolicyLocked + macAppPolicyLocked).map(TextNormalization.trimmedLowercased).contains(name) { return .locked }
        if tool.availableNow == false { return .unavailable }
        guard let recordedAutonomy = tool.effectiveAutonomy else { return .unknown }
        let autonomy = TextNormalization.trimmedLowercased(recordedAutonomy)
        if autonomy == "blocked" { return .blocked }
        guard tool.availableNow == true, ["auto", "confirm"].contains(autonomy) else { return .unknown }
        if autonomy == "confirm" { return .approval }
        if !name.isEmpty, alwaysOnTools.map(TextNormalization.trimmedLowercased).contains(name) { return .active }
        return tool.modelVisible == nil ? .unknown : .available
    }
}
