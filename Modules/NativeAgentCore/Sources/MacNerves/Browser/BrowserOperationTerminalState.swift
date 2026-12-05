// Blueprint: | `BrowserOperationTerminalState.swift` | Terminal browser run states |

public enum BrowserOperationTerminalState: String, Sendable {
    case succeeded
    case failed
    case denied
    case canceled
}
