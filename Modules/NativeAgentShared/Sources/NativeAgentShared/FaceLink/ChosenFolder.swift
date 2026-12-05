// Blueprint: | `ChosenFolder.swift` | Folder selection and granted resource |

public struct ChosenFolder: Codable, Sendable, Equatable {
    public var label: String
    public var resource: ResourceGrant
    public var writable: Bool
    public init(label: String, resource: ResourceGrant, writable: Bool) {
        self.label = label
        self.resource = resource
        self.writable = writable
    }
}
