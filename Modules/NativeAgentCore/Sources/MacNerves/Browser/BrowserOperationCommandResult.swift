import PersistenceCore
// Blueprint: | `BrowserOperationCommandResult.swift` | Browser transition result and recovery count |

public struct BrowserOperationCommandResult: Sendable {
    public let run: JSONValue?
    public let didTransition: Bool
    public let recoveredCount: Int

    public init(run: JSONValue?, didTransition: Bool, recoveredCount: Int = 0) {
        self.run = run
        self.didTransition = didTransition
        self.recoveredCount = recoveredCount
    }
}
