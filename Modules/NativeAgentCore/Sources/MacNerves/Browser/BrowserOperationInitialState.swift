// Blueprint: | `BrowserOperationInitialState.swift` | Initial browser run states |

public enum BrowserOperationInitialState: String, Sendable {
    case waitingApproval = "waiting_approval"
    case running
}
