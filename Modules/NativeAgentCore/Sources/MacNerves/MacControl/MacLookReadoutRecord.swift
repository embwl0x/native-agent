import PersistenceCore
// Blueprint: | `MacLookReadoutRecord.swift` | Retained screen readout identity and redacted text |

public struct MacLookReadoutRecord: Sendable, Equatable {
    public let handle: String?
    public let path: [Int]
    public let role: String
    public let text: String?
    /// Diff raw text to detect secret changes; emit only the full-context compile redaction.
    public let textJSON: JSONValue?
    public let secret: Bool
    public init(
        handle: String?,
        path: [Int],
        role: String,
        text: String?,
        textJSON: JSONValue? = nil,
        secret: Bool = false
    ) {
        self.handle = handle
        self.path = path
        self.role = role
        self.text = text
        self.textJSON = textJSON
        self.secret = secret
    }
    /// Path-only readouts are diffable within observed topology but cannot survive relayout.
    public static func key(handle: String?, path: [Int]) -> String {
        if let handle, !handle.isEmpty { return handle }
        return "path:" + path.map(String.init).joined(separator: ",")
    }
    public var key: String { Self.key(handle: handle, path: path) }
}
