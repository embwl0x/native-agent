import Foundation
// Blueprint: | `ResearchHTTPResponse.swift` | Bounded research HTTP response and final URL evidence |

public struct ResearchHTTPResponse: Sendable {
    public let status: Int
    public let body: Data
    public let contentType: String?
    public let finalURL: URL?
    public let observedBytes: Int
    public let truncated: Bool

    public init(status: Int, body: Data, contentType: String?, finalURL: URL?, observedBytes: Int, truncated: Bool) {
        self.status = status; self.body = body; self.contentType = contentType
        self.finalURL = finalURL; self.observedBytes = observedBytes; self.truncated = truncated
    }
}
