import Foundation
import NativeAgentCore
import PersistenceCore
// Blueprint: | `Turn+ToolNotices.swift` | A turn's explicit notice sink; no ambient notice route |

extension Turn {
    public func notice(_ kind: String, _ text: String) async { await notices?(kind, text) }
}
