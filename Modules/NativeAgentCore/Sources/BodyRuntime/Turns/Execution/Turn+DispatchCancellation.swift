import Foundation
import NativeAgentCore
// Blueprint: | `Turn+DispatchCancellation.swift` | Hold the dispatch cancellation flag on its turn |

private enum CancelFlagPart: NativeAgentCore.TurnPart {
    static let unset: URL? = nil
}

extension Turn {
    package var cancelFlagPath: URL? {
        get { self[CancelFlagPart.self] }
        set { self[CancelFlagPart.self] = newValue }
    }
}
