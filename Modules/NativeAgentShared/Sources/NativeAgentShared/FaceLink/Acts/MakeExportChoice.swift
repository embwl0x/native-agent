// Blueprint: | `MakeExportChoice.swift` | Make export destination choice and label |

public struct MakeExportChoice: Codable, Sendable, Equatable {
    public var name: String
    public var directory: ResourceGrant?
    public init(name: String, directory: ResourceGrant?) { self.name = name; self.directory = directory }
}
