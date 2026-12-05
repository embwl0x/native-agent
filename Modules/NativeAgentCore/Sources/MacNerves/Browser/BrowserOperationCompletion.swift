import PersistenceCore
// Blueprint: | `BrowserOperationCompletion.swift` | Browser run completion and captured receipt evidence |

public struct BrowserOperationCompletion: Sendable {
    public let id: String
    public let requestDigest: String
    public let state: BrowserOperationTerminalState
    public let opened: Bool
    public let sourceReceipt: JSONValue
    public let screenshotReceipt: JSONValue

    public init(
        id: String,
        requestDigest: String,
        state: BrowserOperationTerminalState,
        opened: Bool,
        sourceReceipt: JSONValue = .null,
        screenshotReceipt: JSONValue = .null
    ) {
        self.id = id
        self.requestDigest = requestDigest
        self.state = state
        self.opened = opened
        self.sourceReceipt = sourceReceipt
        self.screenshotReceipt = screenshotReceipt
    }
}
