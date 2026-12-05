// Blueprint: | `BrowserOperationCommand.swift` | Browser operation transition command |

public enum BrowserOperationCommand: Sendable {
    case start(BrowserOperationStart)
    case complete(BrowserOperationCompletion)
    case cancel(id: String?)
    case recoverStrandedRunning
}
