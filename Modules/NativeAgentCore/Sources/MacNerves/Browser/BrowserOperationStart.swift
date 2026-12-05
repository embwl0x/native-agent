// Blueprint: | `BrowserOperationStart.swift` | Browser run start request and receipt choices |

public struct BrowserOperationStart: Sendable {
    public let id: String
    public let url: String
    public let domain: String
    public let initialState: BrowserOperationInitialState
    public let approvalId: String?
    public let captureSource: Bool
    public let captureScreenshot: Bool
    public let deadlineSeconds: Int?

    public init(
        id: String,
        url: String,
        domain: String,
        initialState: BrowserOperationInitialState,
        approvalId: String? = nil,
        captureSource: Bool = false,
        captureScreenshot: Bool = false,
        deadlineSeconds: Int? = nil
    ) {
        self.id = id
        self.url = url
        self.domain = domain
        self.initialState = initialState
        self.approvalId = approvalId
        self.captureSource = captureSource
        self.captureScreenshot = captureScreenshot
        self.deadlineSeconds = deadlineSeconds
    }
}
