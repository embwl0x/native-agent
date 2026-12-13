import PersistenceCore
// Blueprint: | `MacLookFrameEntry.swift` | Retained AX control identity and redacted pre-action evidence |

public struct MacLookFrameEntry: Sendable, Equatable {
    public let handle: String
    public let path: [Int]
    public let role: String
    public let label: String?
    public let frame: MacAXFrame?
    public let value: String?
    public let enabled: Bool?
    public let ambiguous: Bool
    public let ambiguityNote: String?
    public let labelJSON: JSONValue?
    public let valueJSON: JSONValue?
    public let secret: Bool
    public init(
        handle: String,
        path: [Int],
        role: String,
        label: String?,
        frame: MacAXFrame?,
        value: String? = nil,
        enabled: Bool? = nil,
        ambiguous: Bool = false,
        ambiguityNote: String? = nil,
        labelJSON: JSONValue? = nil,
        valueJSON: JSONValue? = nil,
        secret: Bool = false
    ) {
        self.ambiguous = ambiguous
        self.ambiguityNote = ambiguityNote
        self.labelJSON = labelJSON
        self.valueJSON = valueJSON
        self.secret = secret
        self.handle = handle
        self.path = path
        self.role = role
        self.label = label
        self.frame = frame
        self.value = value
        self.enabled = enabled
    }
}
