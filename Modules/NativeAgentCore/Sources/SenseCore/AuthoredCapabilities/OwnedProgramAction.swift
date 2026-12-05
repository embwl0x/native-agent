import Foundation
import PersistenceCore
// Blueprint: | `OwnedProgramAction.swift` | Authored program action call, effects and limits |

/// Registry facts flow down into Senses; dependencies and permissions never grant action authority.
public struct OwnedProgramAction: Sendable {
    public let id: String
    public let partID: String?
    public let page: String
    public let read: Bool
    public let advisory: Bool
    /// Recordings must not execute nested authored programs.
    public let program: Bool
    public let readOnly: @Sendable ([String: JSONValue]) -> Bool
    public let journaled: Bool
    public let versioned: Bool
    public init(id: String, page: String, read: Bool, advisory: Bool = false, partID: String? = nil, program: Bool = false,
                journaled: Bool = true, versioned: Bool = false, readOnly: @escaping @Sendable ([String: JSONValue]) -> Bool) {
        self.id = id; self.partID = partID; self.page = page; self.read = read; self.advisory = advisory; self.program = program
        self.journaled = journaled; self.versioned = versioned; self.readOnly = readOnly
    }
}
