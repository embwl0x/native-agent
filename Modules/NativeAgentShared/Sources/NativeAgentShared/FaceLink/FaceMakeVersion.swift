import Foundation
// Blueprint: | `FaceMakeVersion.swift` | Make version identity, title and source |

public struct FaceMakeVersion: Codable, Sendable, Equatable {
    public var reference: String
    public var version: String
    public var title: String
    public var date: Date?
    public var prompt: String?
    public var kind: String?
    public init(reference: String, version: String, title: String, date: Date?, prompt: String? = nil, kind: String? = nil) {
        self.reference = reference
        self.version = version
        self.title = title
        self.date = date
        self.prompt = prompt
        self.kind = kind
    }
}
