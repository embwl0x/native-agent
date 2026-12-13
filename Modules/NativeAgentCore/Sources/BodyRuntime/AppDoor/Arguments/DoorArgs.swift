import PersistenceCore
// Blueprint: | `DoorArgs.swift` | Typed input decoded against its declared fields |

protocol DoorArgs: Sendable {
    static var doorFields: [DoorFieldDescriptor] { get }
    static var rootRequired: [String]? { get }
    static func isTransportMetadata(_ key: String) -> Bool
    static var rootSchemaConstraints: [String: JSONValue] { get }
    static var argumentNames: [String: [String]] { get }
    static var argumentReferences: [String: AppAction.ArgumentReference] { get }
    init(door: inout DoorObjectDecoder) throws(DoorDecodeError)
}

extension DoorArgs {
    static var rootRequired: [String]? { doorFields.filter(\.required).map(\.name) }
    static func isTransportMetadata(_ key: String) -> Bool { key.hasPrefix("__") }
    static var rootSchemaConstraints: [String: JSONValue] { [:] }
    static var argumentNames: [String: [String]] { [:] }
    static var argumentReferences: [String: AppAction.ArgumentReference] { [:] }
}
