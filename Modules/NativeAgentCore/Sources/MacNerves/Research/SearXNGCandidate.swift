// Blueprint: | `SearXNGCandidate.swift` | Checked SearXNG setup candidate |

public struct SearXNGCandidate: Sendable, Equatable {
    public let source: String
    public let baseURL: String

    public init(source: String, baseURL: String) {
        self.source = source
        self.baseURL = baseURL
    }
}
