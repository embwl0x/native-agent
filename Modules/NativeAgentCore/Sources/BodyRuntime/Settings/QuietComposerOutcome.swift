import NativeAgentCore
import NativeAgentShared
import PersistenceCore
// Blueprint: | `QuietComposerOutcome.swift` | Composer command result, including the visible pane or the reading of an opened piece |

public struct QuietComposerOutcome: Sendable {
    public var changed: Bool
    public var element: String
    public var detail: String
    public var status: String
    public var refusal: (reason: String, detail: String, effects: ToolFailureError.Effects)?
    public var remedy: JSONValue? = nil
    public var navigation: NavigationReceipt? = nil
    public var made: MadeSight? = nil
    public var paneVisible: Bool? = nil
    public init(changed: Bool, element: String, detail: String, refusal: (reason: String, detail: String, effects: ToolFailureError.Effects)?,
        status: String = "ok") {
        self.changed = changed; self.element = element; self.detail = detail; self.refusal = refusal; self.status = status
    }
    public static func done(_ element: String, _ detail: String, changed: Bool = true, status: String = "ok") -> Self {
        Self(changed: changed, element: element, detail: detail, refusal: nil, status: status)
    }
    public static func refuse(_ element: String, _ reason: String, _ detail: String, effects: ToolFailureError.Effects = .none) -> Self {
        Self(changed: false, element: element, detail: detail, refusal: (reason, detail, effects))
    }
}
