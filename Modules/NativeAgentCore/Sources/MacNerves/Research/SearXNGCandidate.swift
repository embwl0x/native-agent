// Blueprint: | `SearXNGCandidate.swift` | Checked SearXNG setup candidate |

public struct SearXNGCandidate: Sendable, Equatable {
    public let source: String   // "common-port" | "docker"
    public let baseURL: String  // no trailing "/"

    public init(source: String, baseURL: String) {
        self.source = source
        self.baseURL = baseURL
    }
}
